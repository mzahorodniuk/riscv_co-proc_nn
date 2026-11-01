// Description: One autoencoder window on the NN co-processor, with the
//              features from either side (FEAT= in the example Makefiles):
//              - default (FEAT=hls): the RP computes them from the raw samples
//                in NNMEM: FCLR; FWIN win, 208; FFIN 1, dst; WAIT. win must be
//                a 4-byte-aligned NNMEM address (FWIN reads words).
//              - NN_FEAT_CPU (FEAT=cpu): the core's extract_features()
//                (ae_kernel.h), from any memory, then WRF2 x 11; RUN 0, dst;
//                WAIT.
//              The ops go through NN_OP(): APU, or NNCTL with -DNN_BACKEND_AXI
//              (BACKEND=axi). dst: NNMEM address for recon + score, 0 for none.
//              Every function returns the last answer: the score, or an
//              NN_ERR_* answer.

#ifndef AE_WINDOW_H
#define AE_WINDOW_H

#include <stdint.h>

#include "ae_kernel.h"
#include "nn_coproc.h"

#ifdef NN_FEAT_CPU
#define AE_FEAT_NAME   "features on the CPU"
#define AE_CAPS_NEEDED NN_CAPS_INFER
#else
#define AE_FEAT_NAME   "features on the RP"
#define AE_CAPS_NEEDED NN_CAPS_FEAT
#endif

// The RM answers the ops this build issues
static inline int ae_caps_ok(uint32_t caps)
{
    return !NN_IS_ERR(caps) && (caps & AE_CAPS_NEEDED);
}

// Features 2k, 2k+1 of feat[], as WRF2 takes them
static inline uint32_t ae_pack2(int k)
{
    uint32_t lo = (uint16_t)feat[2 * k];
    uint32_t hi = (2 * k + 1 < N_FEAT) ? (uint16_t)feat[2 * k + 1] : 0;
    return lo | (hi << 16);
}

// feat[] -> network -> score. Only WAIT's answer is checked, and over NNCTL the
// WRF2s and RUN are write-issued (2 stores each): the cheapest sequence. A
// swap of the RP in its middle can go unnoticed; see ae_infer_checked(). Kept
// out of line so its cost is what a caller pays.
static __attribute__((noinline)) uint32_t ae_infer(uint32_t dst)
{
#ifdef NN_BACKEND_AXI
    for (int k = 0; k < 11; k++) NN_OPW_AXI(NN_OP_WRF2, k, ae_pack2(k));
    NN_OPW_AXI(NN_OP_RUN, 0, dst);
    return NN_OP_AXI(NN_OP_WAIT, 0, 0);
#else
    NN_OP(NN_OP_WRF2, 0, ae_pack2(0));
    NN_OP(NN_OP_WRF2, 1, ae_pack2(1));
    NN_OP(NN_OP_WRF2, 2, ae_pack2(2));
    NN_OP(NN_OP_WRF2, 3, ae_pack2(3));
    NN_OP(NN_OP_WRF2, 4, ae_pack2(4));
    NN_OP(NN_OP_WRF2, 5, ae_pack2(5));
    NN_OP(NN_OP_WRF2, 6, ae_pack2(6));
    NN_OP(NN_OP_WRF2, 7, ae_pack2(7));
    NN_OP(NN_OP_WRF2, 8, ae_pack2(8));
    NN_OP(NN_OP_WRF2, 9, ae_pack2(9));
    NN_OP(NN_OP_WRF2, 10, ae_pack2(10));
    NN_OP(NN_OP_RUN, 0, dst);
    return NN_OP(NN_OP_WAIT, 0, 0);
#endif
}

// As ae_infer(), but every answer is read and the sequence stops at the first
// error, so an RP swapped in its middle never runs on half the features
static uint32_t ae_infer_checked(uint32_t dst)
{
    uint32_t r = 0;
    for (int k = 0; k < 11 && !NN_IS_ERR(r); k++) r = NN_OP(NN_OP_WRF2, k, ae_pack2(k));
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_RUN, 0, dst);
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_WAIT, 0, 0);
    return r;
}

#ifndef NN_FEAT_CPU
// FCLR; FWIN; FFIN 1; WAIT, every answer checked
static uint32_t ae_rp_window(const int16_t (*win)[3], uint32_t dst)
{
    uint32_t r = NN_OP(NN_OP_FCLR, 0, 0);
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_FWIN, (uintptr_t)win, AE_WINDOW);
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_FFIN, 1, dst);
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_WAIT, 0, 0);
    return r;
}
#endif

// Window win (int16[208][3]) from raw samples to score
static __attribute__((noinline)) uint32_t ae_score_window(const int16_t (*win)[3], uint32_t dst)
{
#ifdef NN_FEAT_CPU
    extract_features(win);
    return ae_infer(dst);
#else
    return ae_rp_window(win, dst);
#endif
}

// As ae_score_window(), with every answer checked (where the RP may be swapped)
static __attribute__((noinline)) uint32_t ae_score_window_checked(const int16_t (*win)[3],
                                                                  uint32_t dst)
{
#ifdef NN_FEAT_CPU
    extract_features(win);
    return ae_infer_checked(dst);
#else
    return ae_rp_window(win, dst);
#endif
}

#endif // AE_WINDOW_H
