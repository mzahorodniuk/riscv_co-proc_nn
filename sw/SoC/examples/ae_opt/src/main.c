// Description:
//   Software-optimised integer autoencoder. Same bit-exact result as ae_int,
//   but restructured using what the Phase-4 profile showed.
//
//   The profile said the machine is memory bound (~6-10 cycles per
//   instruction, single-port BRAM shared by fetch and data), so the wins come
//   from doing fewer memory accesses, not less arithmetic.
//
//   Three changes:
//
//   1. FUSED WINDOW PASS.  ae_int walked the window four times: once per axis
//      for the statistics (stride 3, non-contiguous) and once per pair for the
//      cross products. That is 3*208 + 3*208*2 = 1872 loads. One fused pass
//      reads win[i][0..2] contiguously and computes all nine accumulators at
//      once: 624 loads, a 3x reduction.
//
//   2. CACHED isqrt.  ae_int called isqrt64 twelve times per window for only
//      six distinct values -- sqrt(V[a]) was recomputed in the correlation
//      loop after the std computation had already produced it.
//
//   3. 2x UNROLL of the fused loop, to amortise loop control.
//
//   extract_features() and infer() are marked noinline: at -O2 GCC otherwise
//   inlines everything into main, and the fused loop's nine accumulators
//   spill enough to degrade the (textually unchanged) inference code by 12%.
//
//   Integer addition is exact and associative, so reordering the accumulation
//   cannot change the result: this is still checked bit-exactly against
//   golden.h.

#include "simplyv.h"
#include <stdint.h>

// The kernel itself lives in ae_common/ae_kernel.h so that the co-processor
// examples run the identical compute. This file is the golden-window driver only.
#include "../../ae_common/ae_kernel.h"

int main(void)
{
    simplyv_init();
    enable_perf_counters();

    printf("\n\r=== AE integer, software-optimised ===\n\r");
    printf("fused window pass + cached isqrt + 2x unroll\n\r\n\r");

    uint32_t bad = 0;
    uint32_t feat_cyc = 0, inf_cyc = 0;

    for (int g = 0; g < AE_GOLDEN_N; g++) {
        BARRIER(); uint32_t t0 = rd_mcycle(); BARRIER();
        extract_features(ae_golden_raw[g]);
        BARRIER(); uint32_t t1 = rd_mcycle(); BARRIER();
        infer();
        BARRIER(); uint32_t t2 = rd_mcycle(); BARRIER();

        feat_cyc += t1 - t0;
        inf_cyc  += t2 - t1;

        int32_t score = 0;
        for (int i = 0; i < N_FEAT; i++) {
            int32_t d = (int32_t)recon[i] - (int32_t)feat[i];
            score += d < 0 ? -d : d;
        }

        uint32_t mism = 0;
        for (int i = 0; i < N_FEAT; i++)
            if (feat[i] != ae_golden_feat[g][i] ||
                recon[i] != ae_golden_recon[g][i]) mism++;
        if (mism || score != ae_golden_score[g]) bad++;

        printf("win %d: score=%d (exp %d) mismatch=%u  feat=%u inf=%u cyc\n\r",
               g, score, ae_golden_score[g], mism, t1 - t0, t2 - t1);
    }

    uint32_t n = AE_GOLDEN_N;
    uint32_t fa = feat_cyc / n, ia = inf_cyc / n, tot = fa + ia;

    printf("\n\r--- averages over %u windows ---\n\r", n);
    printf("feature extraction : %u cycles\n\r", fa);
    printf("inference          : %u cycles\n\r", ia);
    printf("total per window   : %u cycles\n\r", tot);
    printf("at 20 MHz          : %u us\n\r", tot / 20u);
    printf("vs ae_int (204295) : %u/100\n\r", (tot * 100u) / 204295u);

    printf("\n\r%s\n\r", bad == 0 ? "RESULT: PASS (bit-exact)"
                                  : "RESULT: FAIL");
    return SIMPLYV_OK;
}
