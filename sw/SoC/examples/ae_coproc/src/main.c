// Description:
//   Autoencoder with inference on the NN co-processor (Stage 2, steps 4, 12).
//   Feature extraction runs on the CPU exactly as in ae_opt; inference is
//   11 x WRF2 (features into the co-processor) + RUN + WAIT (score back).
//   Built here with the APU back-end (custom-0 instructions); ae_coproc_axi
//   builds the same source with -DNN_BACKEND_AXI (loads/stores to NNCTL),
//   which any core can run.
//
//   The loaded RM is identified by INFO RM_ID and checked against its own
//   expected results (golden_rm_<x>.h, from sw/host/nn_rm_export.py). For
//   RM A the co-processor must also equal the CPU's infer() bit for bit, and
//   the CPU inference runs in the same loop so both costs come from one run.
//
//   Second pass, through NNMEM (the memory the CPU shares with the
//   co-processor): the golden windows are copied into NNMEM, features are
//   extracted from there, the CPU stores the 11 feature words into NNMEM, and
//   RUN reads them over port B and writes recon + score back into NNMEM.

#include "simplyv.h"
#include <stdint.h>

#include "../../ae_common/ae_kernel.h"
#include "../../ae_common/nn_coproc.h"
#include "../../ae_common/nn_rm_table.h"

static inline uint32_t pack2(int k) {
    uint32_t lo = (uint16_t)feat[2 * k];
    uint32_t hi = (2 * k + 1 < N_FEAT) ? (uint16_t)feat[2 * k + 1] : 0;
    return lo | (hi << 16);
}

// Features -> co-processor -> score. Kept out of line so its cost is what a
// caller pays.
static __attribute__((noinline)) uint32_t infer_coproc(void)
{
#ifdef NN_BACKEND_AXI
    // WRF2 answers are not needed: issue them by writes (2 stores each)
    for (int k = 0; k < 11; k++) NN_OPW_AXI(NN_OP_WRF2, k, pack2(k));
    NN_OPW_AXI(NN_OP_RUN, 0, 0);
    return NN_OP_AXI(NN_OP_WAIT, 0, 0);
#else
    NN_OP(NN_OP_WRF2, 0, pack2(0));
    NN_OP(NN_OP_WRF2, 1, pack2(1));
    NN_OP(NN_OP_WRF2, 2, pack2(2));
    NN_OP(NN_OP_WRF2, 3, pack2(3));
    NN_OP(NN_OP_WRF2, 4, pack2(4));
    NN_OP(NN_OP_WRF2, 5, pack2(5));
    NN_OP(NN_OP_WRF2, 6, pack2(6));
    NN_OP(NN_OP_WRF2, 7, pack2(7));
    NN_OP(NN_OP_WRF2, 8, pack2(8));
    NN_OP(NN_OP_WRF2, 9, pack2(9));
    NN_OP(NN_OP_WRF2, 10, pack2(10));
    NN_OP(NN_OP_RUN, 0, 0);
    return NN_OP(NN_OP_WAIT, 0, 0);
#endif
}

// NNMEM layout (bus addresses): raw windows, then per window 11 feature
// words and 12 result words (11 recon words + score)
#define NNMEM_BASE    ((uintptr_t)_peripheral_NNMEM_0_start)
#define NNMEM_RAW     ((int16_t (*)[AE_WINDOW][3])NNMEM_BASE)
#define NNMEM_FEAT(g) ((volatile uint32_t *)(NNMEM_BASE + 0x4000 + 0x80 * (g)))
#define NNMEM_RES(g)  ((volatile uint32_t *)(NNMEM_BASE + 0x4000 + 0x80 * (g) + 0x40))

static __attribute__((noinline)) uint32_t infer_coproc_nnmem(int g)
{
    volatile uint32_t *f = NNMEM_FEAT(g);
    for (int k = 0; k < 11; k++) f[k] = pack2(k);
    NN_OP(NN_OP_RUN, (uintptr_t)NNMEM_FEAT(g), (uintptr_t)NNMEM_RES(g));
    return NN_OP(NN_OP_WAIT, 0, 0);
}

int main(void)
{
    simplyv_init();
    enable_perf_counters();

    printf("\n\r=== AE, inference on the NN co-processor, %s ===\n\r", NN_BACKEND_NAME);
#ifdef NN_BACKEND_AXI
    printf("NNCTL status 0x%08x\n\r", NNCTL[NNCTL_STATUS]);
#endif

    uint32_t shim = nn_info(NN_INFO_SHIM);
    uint32_t id   = nn_info(NN_INFO_RM_ID);
    uint32_t crc  = nn_info(NN_INFO_CRC);
    printf("shim 0x%08x  RM_ID 0x%08x  CRC 0x%08x  caps 0x%08x\n\r", shim, id, crc,
           nn_info(NN_INFO_CAPS));

    const nn_rm_t *rm = nn_rm_lookup(id, crc);
    if (!rm) {
        printf("unknown RM\n\r\n\rRESULT: FAIL\n\r");
        return SIMPLYV_ERROR;
    }
    const int16_t (*exp_recon)[21] = rm->recon;
    const int32_t *exp_score = rm->score;
    int is_a = (rm->name == 'A');   // RM A is weights_i12.h, the CPU's network

    // Network shape, as the RM describes it
    uint32_t shape = nn_info(NN_INFO_SHAPE);
    if (NN_IS_ERR(shape)) {
        printf("RM %c (no shape INFO)\n\r\n\r", rm->name);
    } else {
        uint32_t n_layers = shape >> 24;
        printf("RM %c: %u layers, latent after layer %u (%u wide): 21", rm->name, n_layers,
               (shape >> 16) & 0xFF, (shape >> 8) & 0xFF);
        for (uint32_t i = 0; i < n_layers && i < 16; i++)
            printf("-%u", nn_info(NN_INFO_LAYER + i) & 0xFF);
        printf("\n\r\n\r");
    }

    uint32_t bad = 0;
    uint32_t feat_cyc = 0, cop_cyc = 0, cpu_cyc = 0;

    for (int g = 0; g < AE_GOLDEN_N; g++) {
        BARRIER(); uint32_t t0 = rd_mcycle(); BARRIER();
        extract_features(ae_golden_raw[g]);
        BARRIER(); uint32_t t1 = rd_mcycle(); BARRIER();
        uint32_t score = infer_coproc();
        BARRIER(); uint32_t t2 = rd_mcycle(); BARRIER();
        infer();
        BARRIER(); uint32_t t3 = rd_mcycle(); BARRIER();

        feat_cyc += t1 - t0;
        cop_cyc  += t2 - t1;
        cpu_cyc  += t3 - t2;

        uint32_t mism = 0;
        for (int i = 0; i < N_FEAT; i++) {
            if (feat[i] != ae_golden_feat[g][i]) mism++;
            int16_t r = (int16_t)NN_OP(NN_OP_RDO, i, 0);
            if (r != exp_recon[g][i]) mism++;
            if (is_a && r != recon[i]) mism++;   // co-processor == CPU
        }
        if (mism || score != (uint32_t)exp_score[g]) bad++;

        printf("win %d: score=%u (exp %d) mismatch=%u  feat=%u coproc=%u cpu_infer=%u cyc\n\r",
               g, score, exp_score[g], mism, t1 - t0, t2 - t1, t3 - t2);
    }

    uint32_t n = AE_GOLDEN_N;
    uint32_t fa = feat_cyc / n, ca = cop_cyc / n, ia = cpu_cyc / n;
    uint32_t stat = NN_OP(NN_OP_STAT, 0, 0);

    // Second pass: data in NNMEM
    for (int g = 0; g < AE_GOLDEN_N; g++)
        for (int i = 0; i < AE_WINDOW; i++)
            for (int a = 0; a < 3; a++) NNMEM_RAW[g][i][a] = ae_golden_raw[g][i][a];

    uint32_t mbad = 0, mfeat_cyc = 0, mcop_cyc = 0;
    for (int g = 0; g < AE_GOLDEN_N; g++) {
        BARRIER(); uint32_t t0 = rd_mcycle(); BARRIER();
        extract_features(NNMEM_RAW[g]);
        BARRIER(); uint32_t t1 = rd_mcycle(); BARRIER();
        uint32_t score = infer_coproc_nnmem(g);
        BARRIER(); uint32_t t2 = rd_mcycle(); BARRIER();
        mfeat_cyc += t1 - t0;
        mcop_cyc  += t2 - t1;

        uint32_t mism = 0;
        volatile uint32_t *res = NNMEM_RES(g);
        for (int i = 0; i < N_FEAT; i++) {
            if (feat[i] != ae_golden_feat[g][i]) mism++;
            int16_t r = (int16_t)(res[i / 2] >> (16 * (i & 1)));
            if (r != exp_recon[g][i]) mism++;
        }
        if (res[11] != (uint32_t)exp_score[g]) mism++;
        if (mism || score != (uint32_t)exp_score[g]) mbad++;
        printf("nnmem win %d: score=%u (exp %d) mismatch=%u  feat=%u coproc=%u cyc\n\r",
               g, score, exp_score[g], mism, t1 - t0, t2 - t1);
    }
    bad += mbad;

    printf("\n\r--- averages over %u windows ---\n\r", n);
    printf("feature extraction (CPU)  : %u cycles\n\r", fa);
    printf("inference, co-processor   : %u cycles (RM busy %u of them)\n\r", ca, (stat >> 8) & 0x7FFFFF);
    printf("inference, CPU infer()    : %u cycles\n\r", ia);
    printf("total per window, coproc  : %u cycles (CPU only: %u)\n\r", fa + ca, fa + ia);
    printf("inference speed-up        : %u.%02ux\n\r", ia / ca, (ia % ca) * 100 / ca);
    printf("window speed-up           : %u.%02ux\n\r", (fa + ia) / (fa + ca),
           ((fa + ia) % (fa + ca)) * 100 / (fa + ca));

    printf("\n\r--- through NNMEM, averages over %u windows ---\n\r", n);
    printf("feature extraction (CPU, window in NNMEM) : %u cycles\n\r", mfeat_cyc / n);
    printf("inference (11 stores + RUN + WAIT)        : %u cycles\n\r", mcop_cyc / n);
    printf("total per window                          : %u cycles\n\r", (mfeat_cyc + mcop_cyc) / n);

    printf("\n\r%s\n\r", bad == 0 ? "RESULT: PASS (bit-exact)" : "RESULT: FAIL");
    return bad == 0 ? SIMPLYV_OK : SIMPLYV_ERROR;
}
