// Description: Minimal W5500 driver (variable-length data mode, CS driven by
//              the SPI block's CFG register). Data phases move 32 bits per
//              SPI transfer; reads keep up to three transfers in flight.

#include "w5500.h"
#include "mgmt.h"

static uint32_t spi_base = 3;   // div 3: 6.25 MHz until w_set_spi()

void w_set_spi(uint32_t div, uint32_t samp)
{
    spi_base = (div & 0xf) | ((samp & 0x3f) << 16);
    SPI_CFG = spi_base;
}

uint32_t w_spi_cfg(void) { return spi_base; }

static inline void cs_on(void)  { SPI_CFG = spi_base | SPI_CFG_CS; }
static inline void cs_off(void) { SPI_CFG = spi_base; }   // waits for the last transfer

static inline void header(uint16_t addr, uint8_t bsb, int write)
{
    cs_on();
    SPI_TX8 = addr >> 8;
    SPI_TX8 = addr & 0xff;
    SPI_TX8 = (bsb << 3) | (write ? 4 : 0);
}

void w_read(uint16_t addr, uint8_t bsb, uint8_t *buf, uint32_t n)
{
    header(addr, bsb, 0);
    if (((uint32_t)buf & 3) == 0) {
        uint32_t nw = n >> 2, issued = 0, done = 0;
        uint32_t *w = (uint32_t *)buf;
        while (done < nw) {
            while (issued < nw && issued - done < 3) { SPI_TX32C = 0; issued++; }
            w[done++] = SPI_RXLE;
        }
        buf += nw << 2;
        n &= 3;
    }
    while (n--) { SPI_TX8C = 0; *buf++ = SPI_RX; }
    cs_off();
}

void w_write(uint16_t addr, uint8_t bsb, const uint8_t *buf, uint32_t n)
{
    header(addr, bsb, 1);
    if (((uint32_t)buf & 3) == 0) {
        const uint32_t *w = (const uint32_t *)buf;
        for (uint32_t i = 0; i < (n >> 2); i++) SPI_TX32LE = w[i];
        buf += n & ~3u;
        n &= 3;
    }
    while (n--) SPI_TX8 = *buf++;
    cs_off();
}

uint8_t w_r8(uint16_t addr, uint8_t bsb)
{
    uint8_t v;
    w_read(addr, bsb, &v, 1);
    return v;
}

void w_w8(uint16_t addr, uint8_t bsb, uint8_t v) { w_write(addr, bsb, &v, 1); }

uint16_t w_r16(uint16_t addr, uint8_t bsb)
{
    uint8_t b[2];
    w_read(addr, bsb, b, 2);
    return (b[0] << 8) | b[1];
}

void w_w16(uint16_t addr, uint8_t bsb, uint16_t v)
{
    uint8_t b[2] = { v >> 8, v & 0xff };
    w_write(addr, bsb, b, 2);
}

// A 16-bit counter the chip updates on its own: read until two reads agree
// (bounded: a chip that does not answer must not hang the controller)
static uint16_t r16_stable(uint16_t addr, uint8_t bsb)
{
    uint16_t a = w_r16(addr, bsb), b;
    for (int i = 0; i < 16 && (b = w_r16(addr, bsb)) != a; i++) a = b;
    return a;
}

/////////////
// Sockets //
/////////////

// A SEND is in flight on the socket: its SEND_OK is still to be taken
static uint8_t sending[8];

// The TX write pointer, kept here: the chip reads Sn_TX_WR back as it was at
// the last SEND, not as last written, so a second write before a SEND (header,
// then data) would land on top of the first. Loaded from the chip once per
// connection (txwr_ok), then only written.
static uint16_t txwr[8];
static uint8_t  txwr_ok[8];

static uint16_t tx_ptr(int s)
{
    if (!txwr_ok[s]) {
        txwr[s] = w_r16(S_TX_WR, W_SREG(s));
        txwr_ok[s] = 1;
    }
    return txwr[s];
}

static void tx_advance(int s, uint32_t n)
{
    txwr[s] += n;
    w_w16(S_TX_WR, W_SREG(s), txwr[s]);
}

void s_cmd(int s, uint8_t cmd)
{
    w_w8(S_CR, W_SREG(s), cmd);
    for (int i = 0; i < 100000 && w_r8(S_CR, W_SREG(s)); i++) ;
}

uint8_t s_status(int s) { return w_r8(S_SR, W_SREG(s)); }

void s_listen(int s, uint16_t port)
{
    s_cmd(s, CR_CLOSE);
    w_w8(S_IR, W_SREG(s), 0xff);
    sending[s] = 0;                         // its SEND_OK went with the old connection
    txwr_ok[s] = 0;
    w_w8(S_MR, W_SREG(s), 0x21);            // TCP, no delayed ACK
    w_w16(S_PORT, W_SREG(s), port);
    s_cmd(s, CR_OPEN);
    if (s_status(s) == SR_INIT) s_cmd(s, CR_LISTEN);
}

uint32_t s_rx_avail(int s) { return r16_stable(S_RX_RSR, W_SREG(s)); }

void s_rx_read(int s, uint8_t *buf, uint32_t n)
{
    uint16_t rd = w_r16(S_RX_RD, W_SREG(s));
    w_read(rd, W_SRX(s), buf, n);
    w_w16(S_RX_RD, W_SREG(s), rd + n);
    s_cmd(s, CR_RECV);
}

// The words go from the W5500 to the ICAP without the CPU touching them
void s_rx_icap(int s, uint32_t n)
{
    uint16_t rd = w_r16(S_RX_RD, W_SREG(s));
    header(rd, W_SRX(s), 0);
    for (uint32_t i = 0; i < (n >> 2); i++) SPI_TX32I = 0;
    cs_off();
    w_w16(S_RX_RD, W_SREG(s), rd + n);
    s_cmd(s, CR_RECV);
}

uint32_t s_rx_mbus(int s, uint32_t mbus_addr, uint32_t n)
{
    uint32_t nw = n >> 2, issued = 0, done = 0;
    uint16_t rd = w_r16(S_RX_RD, W_SREG(s));
    SYS_STATUS = STATUS_MBUS_ERR;
    header(rd, W_SRX(s), 0);
    while (done < nw) {
        while (issued < nw && issued - done < 3) { SPI_TX32C = 0; issued++; }
        MBUS(mbus_addr + (done << 2)) = SPI_RXLE;
        done++;
    }
    cs_off();
    w_w16(S_RX_RD, W_SREG(s), rd + n);
    s_cmd(s, CR_RECV);
    return SYS_STATUS & STATUS_MBUS_ERR;
}

uint32_t s_tx_free(int s) { return r16_stable(S_TX_FSR, W_SREG(s)); }

int s_tx_wait(int s)
{
    if (!sending[s]) return 0;
    for (;;) {
        uint8_t ir = w_r8(S_IR, W_SREG(s));
        if (ir & IR_SENDOK) {
            w_w8(S_IR, W_SREG(s), IR_SENDOK);
            sending[s] = 0;
            return 0;
        }
        if (ir & (IR_TIMEOUT | IR_DISCON) || s_status(s) != SR_ESTABLISHED) {
            sending[s] = 0;
            return -1;
        }
    }
}

void s_tx_write(int s, const uint8_t *buf, uint32_t n)
{
    w_write(tx_ptr(s), W_STX(s), buf, n);
    tx_advance(s, n);
}

uint32_t s_tx_mbus(int s, uint32_t mbus_addr, uint32_t n)
{
    SYS_STATUS = STATUS_MBUS_ERR;
    header(tx_ptr(s), W_STX(s), 1);
    for (uint32_t i = 0; i < (n >> 2); i++) SPI_TX32LE = MBUS(mbus_addr + (i << 2));
    cs_off();
    tx_advance(s, n);
    return SYS_STATUS & STATUS_MBUS_ERR;
}

void s_tx_send(int s)
{
    s_cmd(s, CR_SEND);
    sending[s] = 1;
}
