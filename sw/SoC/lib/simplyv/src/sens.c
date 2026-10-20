// Description:
//  The core's sensor reads through the AXI Quad SPI (step 19), see sens.h.

#include "simplyv.h"

#ifdef _peripheral_SPI_start

#include "sens.h"

void sens_init(void)
{
    SENS_SPI[SENS_SPI_SRR] = 0xAu;
    SENS_SPI[SENS_SPI_SSR] = 0xFFFFFFFFu;
    SENS_SPI[SENS_SPI_CR]  = SENS_CR_RUN | SENS_CR_TXRST | SENS_CR_RXRST;
}

// Every register access crosses into PBUS (about 100 core cycles), so the
// transfers below use as few as they can: the master is never inhibited (each
// byte written to DTR goes out as soon as the shifter is free; slave select
// is manual, so CS stays low if the core falls behind), and the RX FIFO is
// read once all bytes are in (RXOCC = count - 1).

void sens_xfer(const uint8_t *tx, uint8_t *rx, uint32_t n)
{
    SENS_SPI[SENS_SPI_SSR] = ~1u;                     // CS low
    for (uint32_t k = 0; k < n; k++)
        SENS_SPI[SENS_SPI_DTR] = tx[k];
    while (SENS_SPI[SENS_SPI_RXOCC] != n - 1u || (SENS_SPI[SENS_SPI_SR] & SENS_SR_RX_EMPTY))
        ;
    for (uint32_t k = 0; k < n; k++) {
        uint32_t b = SENS_SPI[SENS_SPI_DRR];
        if (rx) rx[k] = (uint8_t)b;
    }
    SENS_SPI[SENS_SPI_SSR] = 0xFFFFFFFFu;             // CS high
}

uint8_t sens_read_reg(uint8_t reg)
{
    uint8_t tx[2] = { (uint8_t)(0x80u | reg), 0 }, rx[2];
    sens_xfer(tx, rx, 2);
    return rx[1];
}

void sens_write_reg(uint8_t reg, uint8_t val)
{
    uint8_t tx[2] = { (uint8_t)(reg & 0x7Fu), val };
    sens_xfer(tx, 0, 2);
}

void sens_read_xyz(int16_t xyz[3])
{
    SENS_SPI[SENS_SPI_SSR] = ~1u;
    SENS_SPI[SENS_SPI_DTR] = SENS_READ_XYZ;
    for (int k = 0; k < 6; k++)
        SENS_SPI[SENS_SPI_DTR] = 0;
    // all 7 bytes in (RXOCC 6 means 7 entries)
    while (SENS_SPI[SENS_SPI_RXOCC] != 6u)
        ;
    (void)SENS_SPI[SENS_SPI_DRR];                     // the command's slot
    uint32_t b[6];
    for (int k = 0; k < 6; k++)
        b[k] = SENS_SPI[SENS_SPI_DRR];
    SENS_SPI[SENS_SPI_SSR] = 0xFFFFFFFFu;
    xyz[0] = (int16_t)(b[0] | (b[1] << 8));
    xyz[1] = (int16_t)(b[2] | (b[3] << 8));
    xyz[2] = (int16_t)(b[4] | (b[5] << 8));
}

#endif // _peripheral_SPI_start
