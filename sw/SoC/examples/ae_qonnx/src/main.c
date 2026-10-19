// Description:
//   CPU baseline of the step-18 network: the Brevitas QONNX model (int8
//   weights, Q2.14 in and out, FLOOR) computed by the core alone, for the
//   speed-up of RMs F (FINN) and Q (hls4ml), which compute the same model.
//   Features: ae_kernel.h's extract_features() (as ae_opt); network:
//   qonnx_w8a8.h (sw/host/nn_qonnx_c.py), one int32 multiply-accumulate per
//   weight. Checked bit-exactly against RM Q's golden table (golden_rm_q.h):
//   features against golden.h, reconstruction and score against the RM's.
//   Runs on every core (no co-processor); CORE=picorv32 builds without CSRs.

#include "simplyv.h"
#include <stdint.h>

#include "../../ae_common/ae_kernel.h"
#include "../../ae_common/golden_rm_q.h"
#include "../../ae_common/qonnx_w8a8.h"

static int16_t qn_h0[QN_L0_OUT], qn_h1[QN_L1_OUT], qn_h2[QN_L2_OUT], qn_out[QN_L3_OUT];

// y = clip(b + w x >> sh, lo, hi); sh < 0 shifts left
static void qn_layer(const int8_t *w, const int32_t *b, int n_in, int n_out, const int16_t *x,
                     int16_t *y, int sh, int32_t lo, int32_t hi)
{
    for (int o = 0; o < n_out; o++) {
        int32_t acc = b[o];
        const int8_t *wr = w + o * n_in;
        for (int i = 0; i < n_in; i++) acc += (int32_t)x[i] * wr[i];
        int32_t v = sh >= 0 ? acc >> sh : (int32_t)((uint32_t)acc << -sh);
        y[o] = (int16_t)(v < lo ? lo : v > hi ? hi : v);
    }
}

static __attribute__((noinline)) void qn_infer(const int16_t *x)
{
    qn_layer(qn_w0, qn_b0, QN_L0_IN, QN_L0_OUT, x, qn_h0, QN_L0_SH, QN_L0_LO, QN_L0_HI);
    qn_layer(qn_w1, qn_b1, QN_L1_IN, QN_L1_OUT, qn_h0, qn_h1, QN_L1_SH, QN_L1_LO, QN_L1_HI);
    qn_layer(qn_w2, qn_b2, QN_L2_IN, QN_L2_OUT, qn_h1, qn_h2, QN_L2_SH, QN_L2_LO, QN_L2_HI);
    qn_layer(qn_w3, qn_b3, QN_L3_IN, QN_L3_OUT, qn_h2, qn_out, QN_L3_SH, QN_L3_LO, QN_L3_HI);
}

int main(void)
{
    simplyv_init();
    enable_perf_counters();

    printf("\n\r=== AE QONNX w8a8 (step 18), CPU only ===\n\r");

    uint32_t bad = 0;
    uint32_t feat_cyc = 0, inf_cyc = 0;

    for (int g = 0; g < AE_GOLDEN_N; g++) {
        BARRIER(); uint32_t t0 = rd_mcycle(); BARRIER();
        extract_features(ae_golden_raw[g]);
        BARRIER(); uint32_t t1 = rd_mcycle(); BARRIER();
        qn_infer(feat);
        BARRIER(); uint32_t t2 = rd_mcycle(); BARRIER();

        feat_cyc += t1 - t0;
        inf_cyc  += t2 - t1;

        int32_t score = 0;
        for (int i = 0; i < N_FEAT; i++) {
            int32_t d = (int32_t)qn_out[i] - (int32_t)feat[i];
            score += d < 0 ? -d : d;
        }

        uint32_t mism = 0;
        for (int i = 0; i < N_FEAT; i++)
            if (feat[i] != ae_golden_feat[g][i] || qn_out[i] != rm_q_golden_recon[g][i]) mism++;
        if (mism || score != rm_q_golden_score[g]) bad++;

        printf("win %d: score=%d (exp %d) mismatch=%u  feat=%u inf=%u cyc\n\r",
               g, score, rm_q_golden_score[g], mism, t1 - t0, t2 - t1);
    }

    uint32_t n = AE_GOLDEN_N;
    uint32_t fa = feat_cyc / n, ia = inf_cyc / n, tot = fa + ia;

    printf("\n\r--- averages over %u windows ---\n\r", n);
    printf("feature extraction : %u cycles\n\r", fa);
    printf("inference          : %u cycles\n\r", ia);
    printf("total per window   : %u cycles\n\r", tot);
    printf("at 20 MHz          : %u us\n\r", tot / 20u);

    printf("\n\r%s\n\r", bad == 0 ? "RESULT: PASS (bit-exact)" : "RESULT: FAIL");
    return bad == 0 ? SIMPLYV_OK : SIMPLYV_ERROR;
}
