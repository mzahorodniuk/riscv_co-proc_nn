// Description:
//   Nucleo-F446RE as the SoC's sensor: an SPI slave with the LSM6DSO layout on
//   Pmod JB, replaying the
//   samples the host streams over the ST-LINK virtual COM port
//   (sw/host/sensor_emu_stream.py) at ODR_HZ.
//
//   Host -> Nucleo (USART2, PA3): raw samples, 6 bytes each (int16 x, y, z,
//   Q2.14, little endian), into a circular DMA ring. The sample
//   (0x8000, 0x8000, 0x8000) ends a ride: DRDY then pauses GAP_MS, which is how
//   the FPGA sees the ride boundary.
//
//   Nucleo -> host (USART2, PA2), text lines:
//     READY <ring samples> <credit samples>  idle, every 500 ms
//     C                                       <credit samples> more may be sent
//     S <ride> <samples> <reads> <overruns> <underruns>   a ride has ended
//   reads: sample reads (0xA8) by the FPGA; overruns: samples the FPGA did not
//   read before the next one (overwritten, as the LSM6DSO does); underruns:
//   ticks with no sample in the ring inside a ride (host too slow).
//
//   SPI1 slave, mode 0, hardware NSS (PA4, CS_n), SCK PB3, MISO PB4, MOSI PB5;
//   DRDY on PA8 (active high, latched: high from a new sample until CS_n
//   falls). Every transfer is 7 bytes of DMA prepared beforehand: a dummy byte
//   in the command's slot, then X_L X_H Y_L Y_H Z_L Z_H, which answers 0xA8
//   (read from 0x28, auto-increment). Before the stream starts, the bytes are
//   all WHO_AM_I (0x6C), which answers 0x8F. On every CS_n rise the SPI is
//   reset and re-armed, so a short transfer (2 bytes for a register) leaves
//   nothing behind.
//
//   LD2 (PA5) is on while streaming.

#include "stm32f4xx_hal.h"
#include "stm32f4xx_ll_exti.h"
#include "stm32f4xx_ll_system.h"
#include <stdio.h>
#include <string.h>

#ifndef ODR_HZ
#define ODR_HZ 208
#endif
#ifndef GAP_MS
#define GAP_MS 1000
#endif
#ifndef UART_BAUD
#define UART_BAUD 115200
#endif

#define SAMPLE_BYTES   6u
#define RING_SAMPLES   8192u                          // 48 KiB, ~39 s at 208 Hz
#define RING_BYTES     (RING_SAMPLES * SAMPLE_BYTES)
#define CREDIT_SAMPLES 1024u
#define PREFILL_BYTES  (256u * SAMPLE_BYTES)          // start once this much is in
#define IDLE_TICKS     (ODR_HZ / 2)                   // empty ring this long: stream over
#define QUIET_TICKS    (ODR_HZ / 10)                  // idle and RX quiet: drop leftovers
#define GAP_TICKS      ((uint32_t)GAP_MS * ODR_HZ / 1000u)

#define XFER_BYTES     7u                             // 0xA8 + 6 data bytes
#define CMD_READ_XYZ   0xA8u
#define WHO_AM_I       0x6Cu

#define DRDY_HIGH()    (GPIOA->BSRR = GPIO_PIN_8)
#define DRDY_LOW()     (GPIOA->BSRR = (uint32_t)GPIO_PIN_8 << 16)
#define DRDY_IS_HIGH() ((GPIOA->ODR & GPIO_PIN_8) != 0)
#define LED(on)        (GPIOA->BSRR = (on) ? GPIO_PIN_5 : (uint32_t)GPIO_PIN_5 << 16)

static UART_HandleTypeDef huart2;
static DMA_HandleTypeDef hdma_uart_rx;
static SPI_HandleTypeDef hspi1;
static DMA_HandleTypeDef hdma_spi_tx, hdma_spi_rx;
static TIM_HandleTypeDef htim6;

static uint8_t ring[RING_BYTES];
static uint8_t tx[XFER_BYTES], rx[XFER_BYTES];
static uint8_t next_tx[SAMPLE_BYTES];

// Shared by the TIM6 and EXTI4 handlers (same priority: they never nest)
static uint32_t rd, last_wr, quiet, idle_ticks, gap_left;
static volatile int streaming, pending, cs_low;
static volatile uint32_t consumed, credits_owed;
static volatile uint32_t ride, ride_samples, ride_reads, ride_overruns, ride_underruns;

// Ride reports for the main loop
#define REPORTS 8u
static volatile uint32_t rep[REPORTS][5], rep_wr, rep_rd;

////////////////////////////////////////////////////////////////////////
// SPI slave                                                           //
////////////////////////////////////////////////////////////////////////

// Reset SPI1 and its DMA, and prepare the next transfer from tx[]
static void spi_arm(void)
{
    HAL_DMA_Abort(&hdma_spi_tx);
    HAL_DMA_Abort(&hdma_spi_rx);
    __HAL_RCC_SPI1_FORCE_RESET();      // drops a byte left in DR by a short transfer
    __HAL_RCC_SPI1_RELEASE_RESET();
    HAL_SPI_Init(&hspi1);
    rx[0] = 0;
    // RM0390 order: RXDMAEN, streams, TXDMAEN, SPE
    SPI1->CR2 |= SPI_CR2_RXDMAEN;
    HAL_DMA_Start(&hdma_spi_rx, (uint32_t)&SPI1->DR, (uint32_t)rx, XFER_BYTES);
    HAL_DMA_Start(&hdma_spi_tx, (uint32_t)tx, (uint32_t)&SPI1->DR, XFER_BYTES);
    SPI1->CR2 |= SPI_CR2_TXDMAEN;
    SPI1->CR1 |= SPI_CR1_SPE;
}

static void load_who_am_i(void)
{
    memset(tx, WHO_AM_I, sizeof tx);
    tx[0] = 0;
}

// The pending sample into the transfer, DRDY up (CS_n high only)
static void load_pending(void)
{
    if (pending) {
        tx[0] = 0;
        memcpy(&tx[1], next_tx, SAMPLE_BYTES);
        pending = 0;
        spi_arm();
        DRDY_HIGH();
    } else {
        spi_arm();
    }
}

// CS_n, both edges
void EXTI4_IRQHandler(void)
{
    __HAL_GPIO_EXTI_CLEAR_IT(GPIO_PIN_4);
    if (!(GPIOA->IDR & GPIO_PIN_4)) {
        cs_low = 1;
        DRDY_LOW();                    // latched DRDY: cleared as the read starts
    } else {
        cs_low = 0;
        if (rx[0] == CMD_READ_XYZ) ride_reads++;
        load_pending();
    }
}

////////////////////////////////////////////////////////////////////////
// The sample clock                                                    //
////////////////////////////////////////////////////////////////////////

static void report_ride(void)
{
    uint32_t i = rep_wr % REPORTS;
    rep[i][0] = ride;
    rep[i][1] = ride_samples;
    rep[i][2] = ride_reads;
    rep[i][3] = ride_overruns;
    rep[i][4] = ride_underruns;
    rep_wr++;
    ride++;
    ride_samples = ride_reads = ride_overruns = ride_underruns = 0;
}

static void go_idle(void)
{
    if (ride_samples) report_ride();   // the host stopped inside a ride
    streaming = 0;
    pending = 0;
    credits_owed = 0;
    rd = last_wr;                      // drop anything partial
    LED(0);
    load_who_am_i();
    if (!cs_low) spi_arm();
}

void TIM6_DAC_IRQHandler(void)
{
    __HAL_TIM_CLEAR_IT(&htim6, TIM_IT_UPDATE);

    uint32_t wr = RING_BYTES - __HAL_DMA_GET_COUNTER(&hdma_uart_rx);
    uint32_t avail = (wr + RING_BYTES - rd) % RING_BYTES;

    if (!streaming) {
        // Idle: wait for a prefill; on a quiet line, drop leftovers
        if (wr != last_wr) {
            last_wr = wr;
            quiet = 0;
        } else if (++quiet >= QUIET_TICKS) {
            rd = wr;
            quiet = 0;
        }
        if (avail < PREFILL_BYTES) return;
        streaming = 1;
        consumed = 0;
        ride = 1;
        ride_samples = ride_reads = ride_overruns = ride_underruns = 0;
        idle_ticks = 0;
        gap_left = 0;
        LED(1);
    }
    last_wr = wr;

    if (gap_left) {                    // between rides: DRDY stays low
        gap_left--;
        return;
    }
    if (avail < SAMPLE_BYTES) {
        if (ride_samples) ride_underruns++;
        if (++idle_ticks >= IDLE_TICKS) go_idle();
        return;
    }
    idle_ticks = 0;

    uint8_t s[SAMPLE_BYTES];
    for (uint32_t k = 0; k < SAMPLE_BYTES; k++)
        s[k] = ring[(rd + k) % RING_BYTES];
    rd = (rd + SAMPLE_BYTES) % RING_BYTES;
    if (++consumed % CREDIT_SAMPLES == 0) credits_owed++;

    if (s[0] == 0x00 && s[1] == 0x80 && s[2] == 0x00 && s[3] == 0x80 && s[4] == 0x00 && s[5] == 0x80) {
        report_ride();                 // ride end: pause DRDY
        gap_left = GAP_TICKS;
        return;
    }

    ride_samples++;
    if (DRDY_IS_HIGH()) ride_overruns++;   // the previous one was not read
    memcpy(next_tx, s, SAMPLE_BYTES);
    pending = 1;
    if (!cs_low) load_pending();       // else at the CS_n rise
}

void SysTick_Handler(void)
{
    HAL_IncTick();
}

////////////////////////////////////////////////////////////////////////
// Setup                                                               //
////////////////////////////////////////////////////////////////////////

static void fail(void)
{
    __disable_irq();
    for (;;) {
        LED(1);
        for (volatile uint32_t i = 0; i < 2000000u; i++) ;
        LED(0);
        for (volatile uint32_t i = 0; i < 2000000u; i++) ;
    }
}

// 84 MHz from the HSI (no dependency on the ST-LINK's MCO): APB1 42 MHz
// (timers 84 MHz), APB2 84 MHz
static void clock_config(void)
{
    RCC_OscInitTypeDef o = {0};
    RCC_ClkInitTypeDef c = {0};
    __HAL_RCC_PWR_CLK_ENABLE();
    __HAL_PWR_VOLTAGESCALING_CONFIG(PWR_REGULATOR_VOLTAGE_SCALE3);
    o.OscillatorType = RCC_OSCILLATORTYPE_HSI;
    o.HSIState = RCC_HSI_ON;
    o.HSICalibrationValue = RCC_HSICALIBRATION_DEFAULT;
    o.PLL.PLLState = RCC_PLL_ON;
    o.PLL.PLLSource = RCC_PLLSOURCE_HSI;
    o.PLL.PLLM = 16;
    o.PLL.PLLN = 336;
    o.PLL.PLLP = RCC_PLLP_DIV4;
    o.PLL.PLLQ = 7;
    o.PLL.PLLR = 2;
    if (HAL_RCC_OscConfig(&o) != HAL_OK) fail();
    c.ClockType = RCC_CLOCKTYPE_HCLK | RCC_CLOCKTYPE_SYSCLK | RCC_CLOCKTYPE_PCLK1 | RCC_CLOCKTYPE_PCLK2;
    c.SYSCLKSource = RCC_SYSCLKSOURCE_PLLCLK;
    c.AHBCLKDivider = RCC_SYSCLK_DIV1;
    c.APB1CLKDivider = RCC_HCLK_DIV2;
    c.APB2CLKDivider = RCC_HCLK_DIV1;
    if (HAL_RCC_ClockConfig(&c, FLASH_LATENCY_2) != HAL_OK) fail();
}

static void gpio_config(void)
{
    GPIO_InitTypeDef g = {0};
    __HAL_RCC_GPIOA_CLK_ENABLE();
    __HAL_RCC_GPIOB_CLK_ENABLE();
    __HAL_RCC_SYSCFG_CLK_ENABLE();

    // DRDY (PA8), LD2 (PA5)
    DRDY_LOW();
    LED(0);
    g.Pin = GPIO_PIN_8 | GPIO_PIN_5;
    g.Mode = GPIO_MODE_OUTPUT_PP;
    g.Pull = GPIO_NOPULL;
    g.Speed = GPIO_SPEED_FREQ_HIGH;
    HAL_GPIO_Init(GPIOA, &g);

    // USART2: PA2 TX, PA3 RX (the ST-LINK VCP)
    g.Pin = GPIO_PIN_2 | GPIO_PIN_3;
    g.Mode = GPIO_MODE_AF_PP;
    g.Pull = GPIO_PULLUP;
    g.Speed = GPIO_SPEED_FREQ_VERY_HIGH;
    g.Alternate = GPIO_AF7_USART2;
    HAL_GPIO_Init(GPIOA, &g);

    // SPI1: PA4 NSS (pull-up: deselected while unwired), PB3 SCK, PB4 MISO, PB5 MOSI
    g.Pin = GPIO_PIN_4;
    g.Mode = GPIO_MODE_AF_PP;
    g.Pull = GPIO_PULLUP;
    g.Alternate = GPIO_AF5_SPI1;
    HAL_GPIO_Init(GPIOA, &g);
    g.Pin = GPIO_PIN_3 | GPIO_PIN_4 | GPIO_PIN_5;
    g.Pull = GPIO_NOPULL;
    HAL_GPIO_Init(GPIOB, &g);

    // EXTI4 on PA4 too: the input path stays live in AF mode
    LL_SYSCFG_SetEXTISource(LL_SYSCFG_EXTI_PORTA, LL_SYSCFG_EXTI_LINE4);
    LL_EXTI_EnableRisingTrig_0_31(LL_EXTI_LINE_4);
    LL_EXTI_EnableFallingTrig_0_31(LL_EXTI_LINE_4);
    LL_EXTI_ClearFlag_0_31(LL_EXTI_LINE_4);
    LL_EXTI_EnableIT_0_31(LL_EXTI_LINE_4);
}

static void dma_config(DMA_HandleTypeDef *h, DMA_Stream_TypeDef *s, uint32_t ch, uint32_t dir, uint32_t mode)
{
    h->Instance = s;
    h->Init.Channel = ch;
    h->Init.Direction = dir;
    h->Init.PeriphInc = DMA_PINC_DISABLE;
    h->Init.MemInc = DMA_MINC_ENABLE;
    h->Init.PeriphDataAlignment = DMA_PDATAALIGN_BYTE;
    h->Init.MemDataAlignment = DMA_MDATAALIGN_BYTE;
    h->Init.Mode = mode;
    h->Init.Priority = DMA_PRIORITY_HIGH;
    h->Init.FIFOMode = DMA_FIFOMODE_DISABLE;
    if (HAL_DMA_Init(h) != HAL_OK) fail();
}

static void periph_config(void)
{
    __HAL_RCC_DMA1_CLK_ENABLE();
    __HAL_RCC_DMA2_CLK_ENABLE();
    __HAL_RCC_USART2_CLK_ENABLE();
    __HAL_RCC_SPI1_CLK_ENABLE();
    __HAL_RCC_TIM6_CLK_ENABLE();

    // USART2 RX: DMA1 stream 5 channel 4, circular over the sample ring
    huart2.Instance = USART2;
    huart2.Init.BaudRate = UART_BAUD;
    huart2.Init.WordLength = UART_WORDLENGTH_8B;
    huart2.Init.StopBits = UART_STOPBITS_1;
    huart2.Init.Parity = UART_PARITY_NONE;
    huart2.Init.Mode = UART_MODE_TX_RX;
    huart2.Init.HwFlowCtl = UART_HWCONTROL_NONE;
    huart2.Init.OverSampling = UART_OVERSAMPLING_16;
    if (HAL_UART_Init(&huart2) != HAL_OK) fail();
    dma_config(&hdma_uart_rx, DMA1_Stream5, DMA_CHANNEL_4, DMA_PERIPH_TO_MEMORY, DMA_CIRCULAR);
    __HAL_LINKDMA(&huart2, hdmarx, hdma_uart_rx);
    // The DMA's and USART's interrupts stay off in the NVIC: the ring is polled
    if (HAL_UART_Receive_DMA(&huart2, ring, RING_BYTES) != HAL_OK) fail();

    // SPI1 slave, mode 0, MSB first, hardware NSS; SPI1_RX DMA2 stream 0, SPI1_TX
    // DMA2 stream 3, both channel 3, started by spi_arm() without interrupts
    hspi1.Instance = SPI1;
    hspi1.Init.Mode = SPI_MODE_SLAVE;
    hspi1.Init.Direction = SPI_DIRECTION_2LINES;
    hspi1.Init.DataSize = SPI_DATASIZE_8BIT;
    hspi1.Init.CLKPolarity = SPI_POLARITY_LOW;
    hspi1.Init.CLKPhase = SPI_PHASE_1EDGE;
    hspi1.Init.NSS = SPI_NSS_HARD_INPUT;
    hspi1.Init.BaudRatePrescaler = SPI_BAUDRATEPRESCALER_2;
    hspi1.Init.FirstBit = SPI_FIRSTBIT_MSB;
    hspi1.Init.TIMode = SPI_TIMODE_DISABLE;
    hspi1.Init.CRCCalculation = SPI_CRCCALCULATION_DISABLE;
    hspi1.Init.CRCPolynomial = 7;
    if (HAL_SPI_Init(&hspi1) != HAL_OK) fail();
    dma_config(&hdma_spi_rx, DMA2_Stream0, DMA_CHANNEL_3, DMA_PERIPH_TO_MEMORY, DMA_NORMAL);
    dma_config(&hdma_spi_tx, DMA2_Stream3, DMA_CHANNEL_3, DMA_MEMORY_TO_PERIPH, DMA_NORMAL);
    load_who_am_i();
    spi_arm();

    // TIM6: 84 MHz / 84 = 1 MHz, update every 1e6 / ODR_HZ ticks
    htim6.Instance = TIM6;
    htim6.Init.Prescaler = 83;
    htim6.Init.CounterMode = TIM_COUNTERMODE_UP;
    htim6.Init.Period = 1000000u / ODR_HZ - 1u;
    htim6.Init.AutoReloadPreload = TIM_AUTORELOAD_PRELOAD_ENABLE;
    if (HAL_TIM_Base_Init(&htim6) != HAL_OK) fail();

    // SysTick above both (HAL timeouts); TIM6 and EXTI4 equal, so they never nest
    HAL_NVIC_SetPriority(SysTick_IRQn, 0, 0);
    HAL_NVIC_SetPriority(EXTI4_IRQn, 1, 0);
    HAL_NVIC_SetPriority(TIM6_DAC_IRQn, 1, 0);
    HAL_NVIC_EnableIRQ(EXTI4_IRQn);
    HAL_NVIC_EnableIRQ(TIM6_DAC_IRQn);
    if (HAL_TIM_Base_Start_IT(&htim6) != HAL_OK) fail();
}

static void uart_puts(const char *s)
{
    HAL_UART_Transmit(&huart2, (uint8_t *)s, (uint16_t)strlen(s), 100);
}

int main(void)
{
    HAL_Init();
    clock_config();
    gpio_config();
    periph_config();

    char line[80];
    uint32_t last_ready = 0;
    for (;;) {
        while (credits_owed) {
            __disable_irq();
            credits_owed--;
            __enable_irq();
            uart_puts("C\n");
        }
        while (rep_rd != rep_wr) {
            const volatile uint32_t *r = rep[rep_rd % REPORTS];
            snprintf(line, sizeof line, "S %lu %lu %lu %lu %lu\n", (unsigned long)r[0],
                     (unsigned long)r[1], (unsigned long)r[2], (unsigned long)r[3], (unsigned long)r[4]);
            uart_puts(line);
            rep_rd++;
        }
        if (!streaming && HAL_GetTick() - last_ready >= 500u) {
            last_ready = HAL_GetTick();
            snprintf(line, sizeof line, "READY %u %u %u\n", RING_SAMPLES, CREDIT_SAMPLES, ODR_HZ);
            uart_puts(line);
        }
    }
}
