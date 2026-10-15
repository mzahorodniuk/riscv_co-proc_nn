// Description:
//  Driver of the sensor DMA (step 17, hw/xilinx/rtl/sdma/sdma_top.sv): an SPI
//  sensor's samples (int16 x, y, z, Q2.14) stream into a ring in NNMEM, and
//  every `hop` samples an interrupt (PLIC line 7) names the latest window.
//  The CPU only has the co-processor score that window where it lies.
//
//  Ring layout: sample i of the stream sits at ring index i mod len, byte
//  6 * index of the even ring; with the mirror on, also at index (i - 1) mod
//  len of the odd ring, so that a window starting at an odd index is 4-byte
//  aligned there (FWIN reads words). len must be even; without the mirror,
//  hop must be even too.

#ifndef SDMA_H
#define SDMA_H

#include <stdint.h>
#include "simplyv_conf.h"

#ifdef _peripheral_SDMA_0_start

#define SDMA_BASE ((uintptr_t)_peripheral_SDMA_0_start)
#define SDMA      ((volatile uint32_t *)SDMA_BASE)

// Registers (word index)
#define SDMA_CTRL        (0x00 / 4)
#define SDMA_STATUS      (0x04 / 4)
#define SDMA_SPI_CFG     (0x08 / 4)
#define SDMA_CMD         (0x0C / 4)
#define SDMA_PERIOD      (0x10 / 4)
#define SDMA_RING_BASE   (0x14 / 4)
#define SDMA_RING_ODD    (0x18 / 4)
#define SDMA_RING_LEN    (0x1C / 4)
#define SDMA_WIN         (0x20 / 4)
#define SDMA_HOP         (0x24 / 4)
#define SDMA_SAMPLE_CNT  (0x28 / 4)
#define SDMA_WIN_START   (0x2C / 4)
#define SDMA_WIN_IDX     (0x30 / 4)
#define SDMA_WIN_CNT     (0x34 / 4)
#define SDMA_MISSED      (0x38 / 4)
#define SDMA_IRQ         (0x3C / 4)
#define SDMA_SPI         (0x40 / 4)   // + mgmt_spi register, only while EN = 0
#define SDMA_EMU_PUSH_XY (0x80 / 4)
#define SDMA_EMU_PUSH_Z  (0x84 / 4)
#define SDMA_EMU_LEVEL   (0x88 / 4)
#define SDMA_EMU_PERIOD  (0x8C / 4)
#define SDMA_EMU_WINDOW  (0x800 / 4)  // push window: {y, x} at even words, z at odd

// CTRL bits
#define SDMA_CTRL_EN     0x01u
#define SDMA_CTRL_TIMER  0x02u        // trigger: PERIOD timer instead of DRDY
#define SDMA_CTRL_MIRROR 0x04u
#define SDMA_CTRL_EMU    0x08u        // the built-in sensor emulator, not Pmod JB
#define SDMA_CTRL_IRQ_EN 0x10u

// STATUS bits
#define SDMA_ST_BUSY     0x01u
#define SDMA_ST_PEND     0x02u
#define SDMA_ST_ERR      0x04u
#define SDMA_ST_OVR      0x08u        // a trigger was lost while busy
#define SDMA_ST_EMU      0x100u       // emulator built in
#define SDMA_MAGIC       0x5344u      // STATUS[31:16]

#define SDMA_EMU_DROPPED 0x80000000u  // EMU_LEVEL: a push found the FIFO full

// mgmt_spi registers behind SDMA_SPI (pass-through)
#define SDMA_SPI_R_CFG   0
#define SDMA_SPI_R_TX8   2
#define SDMA_SPI_R_TX8C  3
#define SDMA_SPI_R_RX    7

// Sensor contract (LSM6DSO layout)
#define SDMA_SENS_WHO_AM_I_REG 0x0Fu
#define SDMA_SENS_WHO_AM_I     0x6Cu
#define SDMA_SENS_READ_XYZ     0xA8u  // read, from OUTX_L_A (0x28), auto-increment

#define SDMA_SAMPLE_BYTES 6u

typedef struct {
    uint32_t ring_base;   // even ring (NNMEM address)
    uint32_t ring_odd;    // mirror ring (NNMEM address)
    uint32_t ring_len;    // samples, even
    uint32_t win;         // window length, samples (<= ring_len)
    uint32_t hop;         // samples
    uint32_t mirror;      // 1: keep the mirror ring (any hop); 0: hop must be even
    uint32_t ctrl;        // extra CTRL bits: SDMA_CTRL_EMU, SDMA_CTRL_TIMER
    uint32_t period;      // PERIOD (timer trigger), cycles
    uint32_t spi_div;     // SCLK = 20 MHz / (2 * (div + 1))
    uint32_t spi_samp;    // MISO sample point
} sdma_cfg_t;

// The DMA's defaults: rings at the bottom of NNMEM, 2,048 samples each,
// window 208, hop 104, 2.5 MHz SCLK, 416 Hz timer
void sdma_default_cfg(sdma_cfg_t *c);

// Present (STATUS magic)?
int sdma_probe(void);

// Stop the stream (EN = 0) and wait until the last sample is written
void sdma_stop(void);

// Check c, configure, clear any pending window and start the stream from
// sample 0 (EN = 1, interrupt on). Returns 0, or -1 if c is not usable.
int sdma_start(const sdma_cfg_t *c);

// One SPI transfer through the pass-through (stream stopped): CS low, n
// bytes out of tx (rx gets what comes back, if not NULL), CS high
void sdma_spi_xfer(const uint8_t *tx, uint8_t *rx, uint32_t n, uint32_t div, uint32_t samp);

// Read a sensor register (1-byte address, read bit set here)
uint8_t sdma_sens_read(uint8_t reg, uint32_t div, uint32_t samp);

// Push one sample into the emulator's FIFO; 0, or -1 if it was full
int sdma_emu_push(int16_t x, int16_t y, int16_t z);

// The latest window, as FWIN pieces: one, or two if it wraps around the ring.
// idx is WIN_IDX. Each piece starts 4-byte aligned and has an even count.
typedef struct {
    uint32_t addr[2];
    uint32_t n[2];
    uint32_t pieces;
} sdma_win_t;

static inline void sdma_window_pieces(const sdma_cfg_t *c, uint32_t idx, sdma_win_t *w)
{
    uint32_t base = c->ring_base, p = idx;
    if (idx & 1u) {                       // odd start: the mirror ring, one earlier
        base = c->ring_odd;
        p = idx - 1u;
    }
    uint32_t first = c->ring_len - p;
    w->addr[0] = base + SDMA_SAMPLE_BYTES * p;
    if (first >= c->win) {
        w->n[0] = c->win;
        w->pieces = 1;
    } else {
        w->n[0] = first;
        w->addr[1] = base;
        w->n[1] = c->win - first;
        w->pieces = 2;
    }
}

#endif // _peripheral_SDMA_0_start

#endif // SDMA_H

// Score the window at ring index idx on the NN co-processor:
// FCLR; FWIN (one or two pieces); FFIN 1; WAIT. Returns the score, or an
// NN_ERR_* answer. Defined when this file is included after nn_coproc.h (APU
// or NNCTL backend), hence outside the include guard.
#if defined(_peripheral_SDMA_0_start) && defined(NN_OP_FWIN) && !defined(SDMA_WINDOW_DEFINED)
#define SDMA_WINDOW_DEFINED
static inline uint32_t sdma_window(const sdma_cfg_t *c, uint32_t idx)
{
    sdma_win_t w;
    sdma_window_pieces(c, idx, &w);
    uint32_t r = NN_OP(NN_OP_FCLR, 0, 0);
    for (uint32_t k = 0; k < w.pieces && !NN_IS_ERR(r); k++)
        r = NN_OP(NN_OP_FWIN, w.addr[k], w.n[k]);
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_FFIN, 1, 0);
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_WAIT, 0, 0);
    return r;
}
#endif
