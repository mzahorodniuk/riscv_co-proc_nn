// Description: Minimal W5500 driver: SPI frames, TCP server sockets, and
//              streams from a socket's RX buffer to the ICAP or MBUS.

#ifndef W5500_H
#define W5500_H

#include <stdint.h>

// Block select
#define W_COMMON        0x00
#define W_SREG(s)       (((s) << 2) | 1)
#define W_STX(s)        (((s) << 2) | 2)
#define W_SRX(s)        (((s) << 2) | 3)

// Common registers
#define W_MR            0x0000
#define W_GAR           0x0001
#define W_SUBR          0x0005
#define W_SHAR          0x0009
#define W_SIPR          0x000f
#define W_RTR           0x0019
#define W_RCR           0x001b
#define W_PHYCFGR       0x002e
#define W_VERSIONR      0x0039

// Socket registers
#define S_MR            0x0000
#define S_CR            0x0001
#define S_IR            0x0002
#define S_SR            0x0003
#define S_PORT          0x0004
#define S_DIPR          0x000c
#define S_RXBUF_SIZE    0x001e
#define S_TXBUF_SIZE    0x001f
#define S_TX_FSR        0x0020
#define S_TX_WR         0x0024
#define S_RX_RSR        0x0026
#define S_RX_RD         0x0028

#define CR_OPEN         0x01
#define CR_LISTEN       0x02
#define CR_DISCON       0x08
#define CR_CLOSE        0x10
#define CR_SEND         0x20
#define CR_RECV         0x40

#define SR_CLOSED       0x00
#define SR_INIT         0x13
#define SR_LISTEN       0x14
#define SR_ESTABLISHED  0x17
#define SR_CLOSE_WAIT   0x1c

#define IR_SENDOK       0x10
#define IR_TIMEOUT      0x08
#define IR_DISCON       0x02

void     w_set_spi(uint32_t div, uint32_t samp);
uint32_t w_spi_cfg(void);
void     w_read(uint16_t addr, uint8_t bsb, uint8_t *buf, uint32_t n);
void     w_write(uint16_t addr, uint8_t bsb, const uint8_t *buf, uint32_t n);
uint8_t  w_r8(uint16_t addr, uint8_t bsb);
void     w_w8(uint16_t addr, uint8_t bsb, uint8_t v);
uint16_t w_r16(uint16_t addr, uint8_t bsb);
void     w_w16(uint16_t addr, uint8_t bsb, uint16_t v);

// Sockets
void     s_cmd(int s, uint8_t cmd);
uint8_t  s_status(int s);
void     s_listen(int s, uint16_t port);
uint32_t s_rx_avail(int s);
void     s_rx_read(int s, uint8_t *buf, uint32_t n);         // n <= available
void     s_rx_icap(int s, uint32_t n);                        // n % 4 == 0
uint32_t s_rx_mbus(int s, uint32_t mbus_addr, uint32_t n);   // n % 4 == 0; MBUS errors
uint32_t s_tx_free(int s);
int      s_tx_wait(int s);                                    // previous SEND done; <0: link lost
void     s_tx_write(int s, const uint8_t *buf, uint32_t n);  // n <= free
uint32_t s_tx_mbus(int s, uint32_t mbus_addr, uint32_t n);   // n % 4 == 0; MBUS errors
void     s_tx_send(int s);

#endif
