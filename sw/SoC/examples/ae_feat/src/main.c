// Description:
//   Autoencoder with feature extraction and inference on the NN co-processor
//   (Stage 2, step 11). The raw golden windows are copied into NNMEM, the
//   memory the CPU shares with the co-processor; a window is then
//     FCLR; FWIN window, 208; FFIN 1, dst; WAIT -> score
//   and the co-processor reads the raw samples over its own port, computes the
//   21 features and runs the network on them.
//   Built here with the APU back-end (custom-0 instructions); ae_feat_axi
//   builds the same source with -DNN_BACKEND_AXI (NNCTL), for any core.
//
//   Pass 1, features only (FFIN 0): the 21 features (RDO 64+i) must equal
//   golden.h and the CPU's extract_features() of the same window.
//   Pass 2, the whole window (FFIN 1): score, recon (RDO and NNMEM) against
//   the loaded RM's golden table (INFO RM_ID + CRC); for RM A also against
//   the CPU's extract_features() + infer() in the same run, which gives the
//   CPU cost of the window from the same binary.

#include "simplyv.h"
#include <stdint.h>

#include "../../ae_common/ae_kernel.h"
#include "../../ae_common/nn_coproc.h"
#include "../../ae_common/nn_rm_table.h"

// NNMEM layout (bus addresses): raw windows, then per window 12 result words
// (11 recon words + score)
#define NNMEM_BASE    ((uintptr_t)_peripheral_NNMEM_0_start)
#define NNMEM_RAW     ((int16_t (*)[AE_WINDOW][3])NNMEM_BASE)
#define NNMEM_RES(g)  ((volatile uint32_t *)(NNMEM_BASE + 0x4000 + 0x80 * (g) + 0x40))

// Features of window g into the feature registers. Kept out of line so its
// cost is what a caller pays.
static __attribute__((noinline)) uint32_t feat_coproc(int g)
{
    uint32_t r = NN_OP(NN_OP_FCLR, 0, 0);
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_FWIN, (uintptr_t)NNMEM_RAW[g], AE_WINDOW);
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_FFIN, 0, 0);
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_WAIT, 0, 0);
    return r;
}

// Window g from raw samples to score, results also into NNMEM_RES(g)
static __attribute__((noinline)) uint32_t window_coproc(int g)
{
    uint32_t r = NN_OP(NN_OP_FCLR, 0, 0);
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_FWIN, (uintptr_t)NNMEM_RAW[g], AE_WINDOW);
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_FFIN, 1, (uintptr_t)NNMEM_RES(g));
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_WAIT, 0, 0);
    return r;
}

static void print_x(const char *what, uint32_t ref, uint32_t cyc)
{
    printf("%-34s: %u.%02ux\n\r", what, ref / cyc, (ref % cyc) * 100 / cyc);
}

int main(void)
{
    simplyv_init();
    enable_perf_counters();

    printf("\n\r=== AE, features + inference on the NN co-processor, %s ===\n\r",
           NN_BACKEND_NAME);
#ifdef NN_BACKEND_AXI
    printf("NNCTL status 0x%08x\n\r", NNCTL[NNCTL_STATUS]);
#endif

    uint32_t shim = nn_info(NN_INFO_SHIM);
    uint32_t id   = nn_info(NN_INFO_RM_ID);
    uint32_t crc  = nn_info(NN_INFO_CRC);
    uint32_t caps = nn_info(NN_INFO_CAPS);
    printf("shim 0x%08x  RM_ID 0x%08x  CRC 0x%08x  caps 0x%08x\n\r", shim, id, crc, caps);

    const nn_rm_t *rm = nn_rm_lookup(id, crc);
    if (!rm || NN_IS_ERR(caps) || !(caps & NN_CAPS_FEAT)) {
        printf("%s\n\r\n\rRESULT: FAIL\n\r", rm ? "RM without feature ops" : "unknown RM");
        return SIMPLYV_ERROR;
    }
    int is_a = (rm->name == 'A');   // RM A is weights_i12.h, the CPU's network
    printf("RM %c\n\r\n\r", rm->name);

    // The raw windows into NNMEM (where a sensor or DMA would put them)
    BARRIER(); uint32_t c0 = rd_mcycle(); BARRIER();
    for (int g = 0; g < AE_GOLDEN_N; g++)
        for (int i = 0; i < AE_WINDOW; i++)
            for (int a = 0; a < 3; a++) NNMEM_RAW[g][i][a] = ae_golden_raw[g][i][a];
    BARRIER(); uint32_t c1 = rd_mcycle(); BARRIER();
    uint32_t copy_cyc = (c1 - c0) / AE_GOLDEN_N;

    uint32_t bad = 0;

    // Pass 1: features only
    uint32_t fcop_cyc = 0, fcpu_cyc = 0, fjob_cyc = 0;
    for (int g = 0; g < AE_GOLDEN_N; g++) {
        BARRIER(); uint32_t t0 = rd_mcycle(); BARRIER();
        uint32_t r = feat_coproc(g);
        BARRIER(); uint32_t t1 = rd_mcycle(); BARRIER();
        extract_features(ae_golden_raw[g]);
        BARRIER(); uint32_t t2 = rd_mcycle(); BARRIER();
        fcop_cyc += t1 - t0;
        fcpu_cyc += t2 - t1;
        fjob_cyc += (NN_OP(NN_OP_STAT, 0, 0) >> 8) & 0x7FFFFF;

        uint32_t mism = (r != 0);
        for (int i = 0; i < N_FEAT; i++) {
            int16_t f = (int16_t)NN_OP(NN_OP_RDO, NN_RDO_FEAT + i, 0);
            if (f != ae_golden_feat[g][i]) mism++;
            if (f != feat[i]) mism++;   // co-processor == CPU
        }
        if (mism) bad++;
        printf("feat win %d: mismatch=%u  coproc=%u cpu=%u cyc\n\r", g, mism, t1 - t0, t2 - t1);
    }

    // Pass 2: the whole window
    uint32_t wcop_cyc = 0, wcpu_cyc = 0, wjob_cyc = 0;
    for (int g = 0; g < AE_GOLDEN_N; g++) {
        BARRIER(); uint32_t t0 = rd_mcycle(); BARRIER();
        uint32_t score = window_coproc(g);
        BARRIER(); uint32_t t1 = rd_mcycle(); BARRIER();
        extract_features(ae_golden_raw[g]);
        infer();
        BARRIER(); uint32_t t2 = rd_mcycle(); BARRIER();
        wcop_cyc += t1 - t0;
        wcpu_cyc += t2 - t1;
        wjob_cyc += (NN_OP(NN_OP_STAT, 0, 0) >> 8) & 0x7FFFFF;

        uint32_t mism = 0;
        volatile uint32_t *res = NNMEM_RES(g);
        for (int i = 0; i < N_FEAT; i++) {
            int16_t r = (int16_t)NN_OP(NN_OP_RDO, i, 0);
            int16_t m = (int16_t)(res[i / 2] >> (16 * (i & 1)));
            if (r != rm->recon[g][i] || m != rm->recon[g][i]) mism++;
            if (is_a && r != recon[i]) mism++;   // co-processor == CPU
        }
        if (res[11] != (uint32_t)rm->score[g]) mism++;
        if (is_a && score != (uint32_t)ae_score()) mism++;
        if (mism || score != (uint32_t)rm->score[g]) bad++;
        printf("win %d: score=%u (exp %d) mismatch=%u  coproc=%u cpu=%u cyc\n\r", g, score,
               rm->score[g], mism, t1 - t0, t2 - t1);
    }

    uint32_t n = AE_GOLDEN_N;
    uint32_t fc = fcop_cyc / n, fu = fcpu_cyc / n, wc = wcop_cyc / n, wu = wcpu_cyc / n;
    printf("\n\r--- averages over %u windows ---\n\r", n);
    printf("raw window into NNMEM (CPU copy)  : %u cycles\n\r", copy_cyc);
    printf("features, co-processor            : %u cycles (FFIN job %u)\n\r", fc, fjob_cyc / n);
    printf("features, CPU extract_features()  : %u cycles\n\r", fu);
    printf("window, co-processor              : %u cycles (FFIN 1 job %u)\n\r", wc, wjob_cyc / n);
    printf("window, CPU (extract + infer)     : %u cycles\n\r", wu);
    print_x("feature speed-up", fu, fc);
    print_x("window speed-up (same run)", wu, wc);
    print_x("window speed-up vs ae_opt 167,232", 167232u, wc);
    print_x("window speed-up vs step 4 104,409", 104409u, wc);
    print_x("same, with the NNMEM copy", 167232u, wc + copy_cyc);

    printf("\n\r%s\n\r", bad == 0 ? "RESULT: PASS (bit-exact)" : "RESULT: FAIL");
    return bad == 0 ? SIMPLYV_OK : SIMPLYV_ERROR;
}
