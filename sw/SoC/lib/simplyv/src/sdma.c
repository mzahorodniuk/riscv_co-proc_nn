// Description:
//  Driver of the sensor DMA (step 17), see sdma.h.

#include "simplyv.h"

#ifdef _peripheral_SDMA_0_start

#include "sdma.h"

void sdma_default_cfg(sdma_cfg_t *c)
{
    c->ring_base = (uint32_t)_peripheral_NNMEM_0_start;
    c->ring_odd  = (uint32_t)_peripheral_NNMEM_0_start + 0x3000u;
    c->ring_len  = 2048;
    c->win       = 208;
    c->hop       = 104;
    c->mirror    = 0;
    c->ctrl      = 0;
    c->period    = 48077;             // 416 Hz at 20 MHz
    c->spi_div   = 3;                 // 2.5 MHz
    c->spi_samp  = 4;
}

int sdma_probe(void)
{
    return (SDMA[SDMA_STATUS] >> 16) == SDMA_MAGIC;
}

void sdma_stop(void)
{
    SDMA[SDMA_CTRL] = SDMA[SDMA_CTRL] & ~(SDMA_CTRL_EN | SDMA_CTRL_IRQ_EN);
    while (SDMA[SDMA_STATUS] & SDMA_ST_BUSY)
        ;
    SDMA[SDMA_IRQ] = 1;
}

int sdma_start(const sdma_cfg_t *c)
{
    uint32_t ring_bytes = SDMA_SAMPLE_BYTES * c->ring_len;
    if (c->ring_len == 0 || (c->ring_len & 1u) || c->ring_len > 0xFFFFu ||
        c->win == 0 || c->win > c->ring_len || c->hop == 0 || c->hop > 0xFFFFu ||
        (!c->mirror && (c->hop & 1u)) || (c->ring_base & 3u) || (c->ring_odd & 3u))
        return -1;
    if (c->mirror && c->ring_odd < c->ring_base + ring_bytes && c->ring_base < c->ring_odd + ring_bytes)
        return -1;                    // overlapping rings

    sdma_stop();
    uint32_t ctrl = (c->ctrl & (SDMA_CTRL_EMU | SDMA_CTRL_TIMER)) | (c->mirror ? SDMA_CTRL_MIRROR : 0);
    SDMA[SDMA_CTRL]      = ctrl;
    SDMA[SDMA_SPI_CFG]   = (c->spi_samp << 16) | c->spi_div;
    SDMA[SDMA_CMD]       = SDMA_SENS_READ_XYZ;
    SDMA[SDMA_PERIOD]    = c->period;
    SDMA[SDMA_RING_BASE] = c->ring_base;
    SDMA[SDMA_RING_ODD]  = c->ring_odd;
    SDMA[SDMA_RING_LEN]  = c->ring_len;
    SDMA[SDMA_WIN]       = c->win;
    SDMA[SDMA_HOP]       = c->hop;
    // EN 0 -> 1 restarts the stream: ring index, counters, pend and err cleared
    SDMA[SDMA_CTRL]      = ctrl | SDMA_CTRL_EN | SDMA_CTRL_IRQ_EN;
    return 0;
}

void sdma_spi_xfer(const uint8_t *tx, uint8_t *rx, uint32_t n, uint32_t div, uint32_t samp)
{
    volatile uint32_t *spi = &SDMA[SDMA_SPI];
    uint32_t cfg = (samp << 16) | div;
    spi[SDMA_SPI_R_CFG] = cfg | (1u << 24);           // CS low
    for (uint32_t k = 0; k < n; k++) {
        spi[SDMA_SPI_R_TX8C] = tx[k];
        uint32_t b = spi[SDMA_SPI_R_RX];              // waits for the byte
        if (rx) rx[k] = (uint8_t)b;
    }
    spi[SDMA_SPI_R_CFG] = cfg;                        // CS high, once the engine is idle
}

uint8_t sdma_sens_read(uint8_t reg, uint32_t div, uint32_t samp)
{
    uint8_t tx[2] = { (uint8_t)(0x80u | reg), 0 }, rx[2];
    sdma_spi_xfer(tx, rx, 2, div, samp);
    return rx[1];
}

int sdma_emu_push(int16_t x, int16_t y, int16_t z)
{
    if ((SDMA[SDMA_EMU_LEVEL] & 0x3FFu) >= 512u)
        return -1;
    SDMA[SDMA_EMU_PUSH_XY] = ((uint32_t)(uint16_t)y << 16) | (uint16_t)x;
    SDMA[SDMA_EMU_PUSH_Z]  = (uint16_t)z;
    return 0;
}

#endif // _peripheral_SDMA_0_start
