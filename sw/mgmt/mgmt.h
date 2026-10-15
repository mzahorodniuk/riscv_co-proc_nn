// Description: Registers of the management controller
//              (hw/xilinx/rtl/mgmt/mgmt_top.sv and its blocks).

#ifndef MGMT_H
#define MGMT_H

#include <stdint.h>

#define REG(a) (*(volatile uint32_t *)(a))

// System
#define SYS_ID       REG(0x10000000)
#define SYS_CTRL     REG(0x10000004)
#define SYS_STATUS   REG(0x10000008)
#define SYS_SCRATCH  REG(0x1000000c)
#define SYS_CYCLE    REG(0x10000010)
#define SYS_BUILD    REG(0x10000014)

#define CTRL_CORE_HOLD  (1u << 0)
#define CTRL_DECOUPLE   (1u << 1)
#define CTRL_SOC_RESET  (1u << 2)
#define STATUS_CORE_HELD (1u << 3)   // SoC: core quiesced and in reset
#define STATUS_MBUS_ERR (1u << 8)

// SPI (W5500)
#define SPI_CFG      REG(0x10000100)
#define SPI_STATUS   REG(0x10000104)
#define SPI_TX8      REG(0x10000108)
#define SPI_TX8C     REG(0x1000010c)
#define SPI_TX32     REG(0x10000110)
#define SPI_TX32C    REG(0x10000114)
#define SPI_TX32I    REG(0x10000118)
#define SPI_RX       REG(0x1000011c)
#define SPI_RXLE     REG(0x10000120)
#define SPI_TX32LE   REG(0x10000124)

#define SPI_CFG_CS   (1u << 24)

// UART tap
#define UART_DIV     REG(0x10000200)
#define UART_RX      REG(0x10000204)
#define UART_TX      REG(0x10000208)
#define UART_STATUS  REG(0x1000020c)

// ICAP
#define ICAP_WR      REG(0x10000300)
#define ICAP_CTRL    REG(0x10000304)
#define ICAP_RD      REG(0x10000308)
#define ICAP_COUNT   REG(0x1000030c)
#define ICAP_REC(i)  REG(0x10000320 + 4 * (i))

#define ICAP_CTRL_RDWRB (1u << 0)
#define ICAP_CTRL_CSIB  (1u << 1)

// MBUS window
#define MBUS(a)      REG(0x80000000u + (a))

#define CLK_HZ       50000000u

#endif
