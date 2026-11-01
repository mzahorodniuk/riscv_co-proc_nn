// Description:
//   Cycle counts of the autoencoder window on the 8 golden windows. Built per
//   FEAT (hls: the RP computes the features; cpu: the core does) and BACKEND
//   (apu: custom-0 instructions, CV32E40P only; axi: NNCTL, any core); see
//   ae_window.h.
//
//   1. The core alone, the baseline of the speed-ups: extract_features() +
//      qn_infer() (the network of RMs F and Q, ae_kernel.h) from the windows in
//      BRAM. Its scores are what the co-processor must answer.
//   2. The raw windows are copied into NNMEM, where a ride chunk lies.
//   3. The parts of the window: hls: the features only (FCLR; FWIN; FFIN 0;
//      WAIT); cpu: extract_features() from NNMEM, then the inference
//      (ae_infer(): WRF2 x 11; RUN; WAIT).
//   4. The whole window (ae_score_window()) from NNMEM.
//   5. The cost of one op through this BACKEND, loop overhead included, with
//      plain BRAM and NNCTL register accesses as the bus reference.

#include "simplyv.h"
#include <stdint.h>

#include "../../ae_common/ae_window.h"

#define NNMEM_RAW ((int16_t (*)[AE_WINDOW][3])_peripheral_NNMEM_0_start)

#define REPS 64

static volatile uint32_t bram_word;
static int32_t cpu_scores[AE_GOLDEN_N];
static uint32_t bad;

static uint32_t stat_cycles(void)
{
    return (NN_OP(NN_OP_STAT, 0, 0) >> 8) & 0x7FFFFF;
}

static void check_score(const char *what, int g, uint32_t score)
{
    if (score != (uint32_t)cpu_scores[g]) {
        bad++;
        printf("%s win %d: score %u, the core's %d\n\r", what, g, score, cpu_scores[g]);
    }
}

#ifndef NN_FEAT_CPU
// The RP's features of window g into its feature registers. Kept out of line
// so its cost is what a caller pays.
static __attribute__((noinline)) uint32_t features_rp(int g)
{
    uint32_t r = NN_OP(NN_OP_FCLR, 0, 0);
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_FWIN, (uintptr_t)NNMEM_RAW[g], AE_WINDOW);
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_FFIN, 0, 0);
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_WAIT, 0, 0);
    return r;
}
#endif

static void print_x(const char *what, uint32_t ref, uint32_t cyc)
{
    printf("%-34s: %u.%02ux\n\r", what, ref / cyc, (ref % cyc) * 100 / cyc);
}

static void row(const char *name, uint32_t t0, uint32_t t1, uint32_t n)
{
    uint32_t c = t1 - t0;
    printf("%-44s %5u.%02u cycles/op\n\r", name, c / n, (c % n) * 100 / n);
}

#define TIME(name, n, body)                                   \
    do {                                                      \
        BARRIER(); uint32_t _t0 = rd_mcycle(); BARRIER();     \
        for (int _i = 0; _i < (n) / 8; _i++) {                \
            body; body; body; body; body; body; body; body;   \
        }                                                     \
        BARRIER(); uint32_t _t1 = rd_mcycle(); BARRIER();     \
        row(name, _t0, _t1, (n));                             \
    } while (0)

int main(void)
{
    simplyv_init();
    enable_perf_counters();
    bad = 0;
    bram_word = 0;

    printf("\n\r=== AE cycle counts, co-processor, %s, %s ===\n\r", AE_FEAT_NAME, NN_BACKEND_NAME);
    uint32_t caps = nn_info(NN_INFO_CAPS);
    printf("RM_ID 0x%08x  caps 0x%08x\n\r\n\r", nn_info(NN_INFO_RM_ID), caps);
    if (!ae_caps_ok(caps)) {
        printf("RM without the ops of this build\n\r\n\rRESULT: FAIL\n\r");
        return SIMPLYV_ERROR;
    }

    // 1. The core alone
    uint32_t cfeat_cyc = 0, cinf_cyc = 0;
    for (int g = 0; g < AE_GOLDEN_N; g++) {
        BARRIER(); uint32_t t0 = rd_mcycle(); BARRIER();
        extract_features(ae_golden_raw[g]);
        BARRIER(); uint32_t t1 = rd_mcycle(); BARRIER();
        qn_infer();
        BARRIER(); uint32_t t2 = rd_mcycle(); BARRIER();
        cfeat_cyc += t1 - t0;
        cinf_cyc  += t2 - t1;
        cpu_scores[g] = cpu_score();
    }

    // 2. The raw windows into NNMEM
    BARRIER(); uint32_t c0 = rd_mcycle(); BARRIER();
    for (int g = 0; g < AE_GOLDEN_N; g++)
        for (int i = 0; i < AE_WINDOW; i++)
            for (int a = 0; a < 3; a++) NNMEM_RAW[g][i][a] = ae_golden_raw[g][i][a];
    BARRIER(); uint32_t c1 = rd_mcycle(); BARRIER();
    uint32_t copy_cyc = (c1 - c0) / AE_GOLDEN_N;

    // 3. The parts of the window
    uint32_t pfeat_cyc = 0, pjob_cyc = 0;
#ifdef NN_FEAT_CPU
    uint32_t pinf_cyc = 0;
#endif
    for (int g = 0; g < AE_GOLDEN_N; g++) {
#ifdef NN_FEAT_CPU
        BARRIER(); uint32_t t0 = rd_mcycle(); BARRIER();
        extract_features(NNMEM_RAW[g]);
        BARRIER(); uint32_t t1 = rd_mcycle(); BARRIER();
        uint32_t score = ae_infer(0);
        BARRIER(); uint32_t t2 = rd_mcycle(); BARRIER();
        pinf_cyc += t2 - t1;
        check_score("inference", g, score);
#else
        BARRIER(); uint32_t t0 = rd_mcycle(); BARRIER();
        uint32_t r = features_rp(g);
        BARRIER(); uint32_t t1 = rd_mcycle(); BARRIER();
        if (NN_IS_ERR(r)) {
            bad++;
            printf("features win %d: answer 0x%08x\n\r", g, r);
        }
#endif
        pfeat_cyc += t1 - t0;
        pjob_cyc  += stat_cycles();
    }

    // 4. The whole window
    uint32_t win_cyc = 0, wjob_cyc = 0;
    for (int g = 0; g < AE_GOLDEN_N; g++) {
        BARRIER(); uint32_t t0 = rd_mcycle(); BARRIER();
        uint32_t score = ae_score_window(NNMEM_RAW[g], 0);
        BARRIER(); uint32_t t1 = rd_mcycle(); BARRIER();
        win_cyc  += t1 - t0;
        wjob_cyc += stat_cycles();
        check_score("window", g, score);
    }

    uint32_t n = AE_GOLDEN_N;
    uint32_t pf = pfeat_cyc / n, wc = win_cyc / n;
    uint32_t cf = cfeat_cyc / n, ci = cinf_cyc / n, cw = cf + ci;
    printf("--- averages over %u windows ---\n\r", n);
    printf("raw window into NNMEM (CPU copy)  : %u cycles\n\r", copy_cyc);
#ifdef NN_FEAT_CPU
    uint32_t pi = pinf_cyc / n;
    printf("features, CPU (window in NNMEM)   : %u cycles\n\r", pf);
    printf("inference, co-processor           : %u cycles\n\r", pi);
    printf("RM busy per run (STAT)            : %u cycles\n\r", pjob_cyc / n);
#else
    printf("features, co-processor            : %u cycles\n\r", pf);
    printf("FFIN 0 job (STAT)                 : %u cycles\n\r", pjob_cyc / n);
#endif
    printf("window, co-processor              : %u cycles\n\r", wc);
#ifndef NN_FEAT_CPU
    printf("FFIN 1 job (STAT)                 : %u cycles\n\r", wjob_cyc / n);
#endif
    printf("features, CPU only                : %u cycles\n\r", cf);
    printf("inference, CPU only               : %u cycles\n\r", ci);
    printf("window, CPU only                  : %u cycles\n\r", cw);
#ifdef NN_FEAT_CPU
    print_x("inference speed-up", ci, pi);
#else
    print_x("feature speed-up", cf, pf);
#endif
    print_x("window speed-up", cw, wc);
    print_x("same, with the NNMEM copy", cw, wc + copy_cyc);

    // 5. One op through this BACKEND
    printf("\n\r--- cost per op, %s ---\n\r", NN_BACKEND_NAME);
    volatile uint32_t sink;
    TIME("empty loop (reference)", REPS, BARRIER());
    TIME("BRAM load", REPS, sink = bram_word);
    TIME("BRAM store", REPS, bram_word = 1);
    TIME("NNCTL register load (ARG_A)", REPS, sink = NNCTL[NNCTL_ARG_A]);
    TIME("NNCTL register store (ARG_A)", REPS, NNCTL[NNCTL_ARG_A] = 1);
#ifdef NN_BACKEND_AXI
    TIME("AXI  INFO 0 (2 stores + load)", REPS, sink = NN_OP_AXI(NN_OP_INFO, NN_INFO_SHIM, 0));
    TIME("AXI  INFO 1 (2 stores + load)", REPS, sink = NN_OP_AXI(NN_OP_INFO, NN_INFO_RM_ID, 0));
    TIME("AXI  INFO 1, read-issue only (load)", REPS, sink = NNCTL[NNCTL_ROP + NN_OP_INFO]);
    TIME("AXI  WRF2 (2 stores + load)", REPS, sink = NN_OP_AXI(NN_OP_WRF2, 0, 0));
    TIME("AXI  WRF2, write-issued (2 stores)", REPS, NN_OPW_AXI(NN_OP_WRF2, 0, 0));
#else
    TIME("APU  INFO 0 (answered by the shim)", REPS, sink = NN_OP_APU(NN_OP_INFO, NN_INFO_SHIM, 0));
    TIME("APU  INFO 1 (round trip through the RP)", REPS, sink = NN_OP_APU(NN_OP_INFO, NN_INFO_RM_ID, 0));
    TIME("APU  WRF2", REPS, NN_OP_APU(NN_OP_WRF2, 0, 0));
#endif
    (void)sink;

    printf("\n\r%s\n\r", bad == 0 ? "RESULT: PASS" : "RESULT: FAIL");
    return bad == 0 ? SIMPLYV_OK : SIMPLYV_ERROR;
}
