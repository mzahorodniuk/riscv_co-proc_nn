// Description:
//  A ring of sensor samples in NNMEM, and the co-processor's windows in it.
//  Shared by the sensor DMA (sdma.h, step 17), which writes the ring itself,
//  and the core's own sensor reads (sens.h, step 19), which write it in
//  software.
//
//  Ring layout: sample i of the stream (int16 x, y, z, Q2.14) sits at ring
//  index i mod len, byte 6 * index of the even ring; with the mirror on, also
//  at index (i - 1) mod len of the odd ring, so that a window starting at an
//  odd index is 4-byte aligned there (FWIN reads words). len must be even;
//  without the mirror, every window must start at an even index.

#ifndef NN_RING_H
#define NN_RING_H

#include <stdint.h>

#define NN_RING_SAMPLE_BYTES 6u

typedef struct {
    uint32_t base;   // even ring (NNMEM address)
    uint32_t odd;    // mirror ring (NNMEM address)
    uint32_t len;    // samples, even
    uint32_t win;    // window length, samples (<= len)
} nn_ring_t;

// A window as FWIN pieces: one, or two if it wraps around the ring. Each piece
// starts 4-byte aligned and has an even count.
typedef struct {
    uint32_t addr[2];
    uint32_t n[2];
    uint32_t pieces;
} nn_ring_win_t;

// The window that starts at ring index idx
static inline void nn_ring_pieces(const nn_ring_t *r, uint32_t idx, nn_ring_win_t *w)
{
    uint32_t base = r->base, p = idx;
    if (idx & 1u) {                       // odd start: the mirror ring, one earlier
        base = r->odd;
        p = idx - 1u;
    }
    uint32_t first = r->len - p;
    w->addr[0] = base + NN_RING_SAMPLE_BYTES * p;
    if (first >= r->win) {
        w->n[0] = r->win;
        w->pieces = 1;
    } else {
        w->n[0] = first;
        w->addr[1] = base;
        w->n[1] = r->win - first;
        w->pieces = 2;
    }
}

#endif // NN_RING_H

// Score the window at ring index idx on the NN co-processor:
// FCLR; FWIN (one or two pieces); FFIN 1; WAIT. Returns the score, or an
// NN_ERR_* answer. Defined when this file is included after nn_coproc.h (APU
// or NNCTL backend), hence outside the include guard.
#if defined(NN_OP_FWIN) && !defined(NN_RING_WINDOW_DEFINED)
#define NN_RING_WINDOW_DEFINED
static inline uint32_t nn_ring_window(const nn_ring_t *r, uint32_t idx)
{
    nn_ring_win_t w;
    nn_ring_pieces(r, idx, &w);
    uint32_t s = NN_OP(NN_OP_FCLR, 0, 0);
    for (uint32_t k = 0; k < w.pieces && !NN_IS_ERR(s); k++)
        s = NN_OP(NN_OP_FWIN, w.addr[k], w.n[k]);
    if (!NN_IS_ERR(s)) s = NN_OP(NN_OP_FFIN, 1, 0);
    if (!NN_IS_ERR(s)) s = NN_OP(NN_OP_WAIT, 0, 0);
    return s;
}
#endif
