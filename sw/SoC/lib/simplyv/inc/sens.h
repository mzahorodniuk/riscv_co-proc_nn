// Description:
//  The core reads the sensor itself (step 19): a Xilinx AXI Quad SPI on PBUS
//  (standard SPI master, one slave select, SCLK = 1.25 MHz) talks to the
//  sensor of the sensor contract (LSM6DSO layout, int16 x, y, z in Q2.14), and
//  its DRDY is PLIC line 7 (level: high until the sample is read). The core
//  stores each sample into the NNMEM ring of nn_ring.h itself.
//
//  The part is not chosen yet: its configuration (output data rate, range,
//  DRDY on its interrupt pin, latched) goes through sens_write_reg() before
//  the stream starts.
//
//  Reference: https://docs.amd.com/r/en-US/pg153-axi-quad-spi

#ifndef SENS_H
#define SENS_H

#include <stdint.h>
#include "simplyv_conf.h"
#include "nn_ring.h"

#ifdef _peripheral_SPI_start

#define SENS_SPI ((volatile uint32_t *)(uintptr_t)_peripheral_SPI_start)

// AXI Quad SPI registers (word index)
#define SENS_SPI_SRR    (0x40 / 4)    // software reset: write 0xA
#define SENS_SPI_CR     (0x60 / 4)
#define SENS_SPI_SR     (0x64 / 4)
#define SENS_SPI_DTR    (0x68 / 4)    // TX FIFO
#define SENS_SPI_DRR    (0x6C / 4)    // RX FIFO
#define SENS_SPI_SSR    (0x70 / 4)    // slave select, active low
#define SENS_SPI_TXOCC  (0x74 / 4)
#define SENS_SPI_RXOCC  (0x78 / 4)

// SPICR bits
#define SENS_CR_SPE      0x002u
#define SENS_CR_MASTER   0x004u
#define SENS_CR_TXRST    0x020u
#define SENS_CR_RXRST    0x040u
#define SENS_CR_MANSS    0x080u       // slave select follows SSR
#define SENS_CR_INHIBIT  0x100u       // master transactions held (not used)
#define SENS_CR_RUN      (SENS_CR_SPE | SENS_CR_MASTER | SENS_CR_MANSS)   // mode 0, MSB first

// SPISR bits
#define SENS_SR_RX_EMPTY 0x01u
#define SENS_SR_TX_EMPTY 0x04u

#define SENS_SPI_FIFO    16u

// Sensor contract (LSM6DSO layout)
#define SENS_WHO_AM_I_REG 0x0Fu
#define SENS_WHO_AM_I     0x6Cu
#define SENS_READ_XYZ     0xA8u       // read, from OUTX_L_A (0x28), auto-increment

// Reset the Quad SPI and make it a mode-0 master with manual slave select,
// deselected between transfers
void sens_init(void);

// One transfer of n <= 16 bytes: select, n bytes out of tx (rx gets what
// comes back, if not NULL), deselect
void sens_xfer(const uint8_t *tx, uint8_t *rx, uint32_t n);

// A sensor register (1-byte address, the read bit set here)
uint8_t sens_read_reg(uint8_t reg);

// Write a sensor register (1-byte address, the read bit clear)
void sens_write_reg(uint8_t reg, uint8_t val);

// The current sample, xyz = {x, y, z}: CS low, 0xA8 and 6 dummies, the 7
// bytes back, CS high. Reading it clears DRDY.
void sens_read_xyz(int16_t xyz[3]);

// Sample xyz into the ring at index idx, and with mirror also into the
// mirror ring at (idx - 1) mod len (nn_ring.h)
static inline void sens_ring_put(const nn_ring_t *r, int mirror, uint32_t idx, const int16_t xyz[3])
{
    volatile int16_t *p = (volatile int16_t *)(uintptr_t)(r->base + NN_RING_SAMPLE_BYTES * idx);
    p[0] = xyz[0];
    p[1] = xyz[1];
    p[2] = xyz[2];
    if (mirror) {
        uint32_t m = idx ? idx - 1u : r->len - 1u;
        p = (volatile int16_t *)(uintptr_t)(r->odd + NN_RING_SAMPLE_BYTES * m);
        p[0] = xyz[0];
        p[1] = xyz[1];
        p[2] = xyz[2];
    }
}

#endif // _peripheral_SPI_start

#endif // SENS_H
