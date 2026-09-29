// Description:
//   Cost of reaching the NN co-processor, per op, through the APU (custom-0
//   instruction, CV32E40P only) and through NNCTL (AXI loads/stores, any
//   core). Each row runs REPS unrolled ops and prints cycles per op (mcycle),
//   loop overhead included, as Stage 1's mem_lat. Plain BRAM and NNCTL
//   register accesses are the bus reference. Every answer is checked, so a
//   wrong result fails the run.
//   coproc_bench_axi builds the same source with -DNN_NO_APU.

#include "simplyv.h"
#include <stdint.h>

#include "../../ae_common/ae_kernel.h"
#include "../../ae_common/golden.h"
#include "../../ae_common/nn_coproc.h"
#include "../../ae_common/nn_rm_table.h"

#define REPS 64

static volatile uint32_t bram_word;
static uint32_t bad;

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

static inline uint32_t pack(int g, int k)
{
    uint32_t lo = (uint16_t)ae_golden_feat[g][2 * k];
    uint32_t hi = (2 * k + 1 < AE_N_FEAT) ? (uint16_t)ae_golden_feat[g][2 * k + 1] : 0;
    return lo | (hi << 16);
}

#ifndef NN_NO_APU
static __attribute__((noinline)) uint32_t inf_apu(int g)
{
    for (int k = 0; k < 11; k++) NN_OP_APU(NN_OP_WRF2, k, pack(g, k));
    NN_OP_APU(NN_OP_RUN, 0, 0);
    return NN_OP_APU(NN_OP_WAIT, 0, 0);
}
#endif

static __attribute__((noinline)) uint32_t inf_axi(int g)
{
    for (int k = 0; k < 11; k++) NN_OP_AXI(NN_OP_WRF2, k, pack(g, k));
    NN_OP_AXI(NN_OP_RUN, 0, 0);
    return NN_OP_AXI(NN_OP_WAIT, 0, 0);
}

static __attribute__((noinline)) uint32_t inf_axiw(int g)
{
    for (int k = 0; k < 11; k++) NN_OPW_AXI(NN_OP_WRF2, k, pack(g, k));
    NN_OPW_AXI(NN_OP_RUN, 0, 0);
    return NN_OP_AXI(NN_OP_WAIT, 0, 0);
}

static void check(const char *what, uint32_t got, uint32_t exp)
{
    if (got != exp) {
        bad++;
        printf("MISMATCH %s: 0x%08x, expected 0x%08x\n\r", what, got, exp);
    }
}

int main(void)
{
    simplyv_init();
    enable_perf_counters();
    bad = 0;
    bram_word = 0;

    printf("\n\r=== NN co-processor access cost ===\n\r");
    uint32_t st = NNCTL[NNCTL_STATUS];
    printf("NNCTL status 0x%08x\n\r", st);
    check("NNCTL magic", st >> 16, NNCTL_MAGIC);

    uint32_t id = NN_OP_AXI(NN_OP_INFO, NN_INFO_RM_ID, 0);
    uint32_t crc = NN_OP_AXI(NN_OP_INFO, NN_INFO_CRC, 0);
    const nn_rm_t *rm = nn_rm_lookup(id, crc);
    printf("RM_ID 0x%08x CRC 0x%08x -> RM %c\n\r\n\r", id, crc, rm ? rm->name : '?');
    if (!rm) bad++;
    uint32_t shim = NN_OP_AXI(NN_OP_INFO, NN_INFO_SHIM, 0);

    volatile uint32_t sink;
    TIME("empty loop (reference)", REPS, BARRIER());
    TIME("BRAM load", REPS, sink = bram_word);
    TIME("BRAM store", REPS, bram_word = 1);
    TIME("NNCTL register load (ARG_A)", REPS, sink = NNCTL[NNCTL_ARG_A]);
    TIME("NNCTL register store (ARG_A)", REPS, NNCTL[NNCTL_ARG_A] = 1);
    printf("\n\r");

#ifndef NN_NO_APU
    TIME("APU  INFO 0 (answered by the shim)", REPS, sink = NN_OP_APU(NN_OP_INFO, NN_INFO_SHIM, 0));
    check("APU shim info", NN_OP_APU(NN_OP_INFO, NN_INFO_SHIM, 0), shim);
    TIME("APU  INFO 1 (round trip through the RP)", REPS, sink = NN_OP_APU(NN_OP_INFO, NN_INFO_RM_ID, 0));
    check("APU RM_ID", NN_OP_APU(NN_OP_INFO, NN_INFO_RM_ID, 0), id);
    TIME("APU  WRF2", REPS, NN_OP_APU(NN_OP_WRF2, 0, 0));
#endif
    TIME("AXI  INFO 0 (2 stores + load)", REPS, sink = NN_OP_AXI(NN_OP_INFO, NN_INFO_SHIM, 0));
    TIME("AXI  INFO 1 (2 stores + load)", REPS, sink = NN_OP_AXI(NN_OP_INFO, NN_INFO_RM_ID, 0));
    check("AXI RM_ID", NN_OP_AXI(NN_OP_INFO, NN_INFO_RM_ID, 0), id);
    TIME("AXI  INFO 1, read-issue only (load)", REPS, sink = NNCTL[NNCTL_ROP + NN_OP_INFO]);
    TIME("AXI  WRF2 (2 stores + load)", REPS, sink = NN_OP_AXI(NN_OP_WRF2, 0, 0));
    TIME("AXI  WRF2, write-issued (2 stores)", REPS, NN_OPW_AXI(NN_OP_WRF2, 0, 0));
    printf("\n\r");

    // One inference on the feature registers, all 8 golden windows
    uint32_t t0, t1, n = AE_GOLDEN_N;
#ifndef NN_NO_APU
    t0 = rd_mcycle();
    for (int g = 0; g < AE_GOLDEN_N; g++) check("APU score", inf_apu(g), rm ? rm->score[g] : 0);
    t1 = rd_mcycle();
    row("APU  inference (11 WRF2 + RUN + WAIT)", t0, t1, n);
#endif
    t0 = rd_mcycle();
    for (int g = 0; g < AE_GOLDEN_N; g++) check("AXI score", inf_axi(g), rm ? rm->score[g] : 0);
    t1 = rd_mcycle();
    row("AXI  inference, read-issued ops", t0, t1, n);
    t0 = rd_mcycle();
    for (int g = 0; g < AE_GOLDEN_N; g++) check("AXI-W score", inf_axiw(g), rm ? rm->score[g] : 0);
    t1 = rd_mcycle();
    row("AXI  inference, write-issued WRF2/RUN", t0, t1, n);

    uint32_t stat = NN_OP_AXI(NN_OP_STAT, 0, 0);
    printf("RM busy per run (STAT): %u cycles\n\r", (stat >> 8) & 0x7FFFFF);

    printf("\n\r%s\n\r", bad == 0 ? "RESULT: PASS" : "RESULT: FAIL");
    return bad == 0 ? SIMPLYV_OK : SIMPLYV_ERROR;
}
