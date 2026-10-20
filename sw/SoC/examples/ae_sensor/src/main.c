// Description:
//   Live sensor stream scored on the NN co-processor. On every DRDY interrupt
//   (PLIC line 7) the core reads the sample through the AXI Quad SPI (Pmod JB),
//   stores it into the NNMEM ring (nn_ring.h; with the mirror ring for odd
//   hops), and every HOP samples, once a whole window is in, has the
//   co-processor score the latest window where it lies (FCLR; FWIN, two pieces
//   if it wraps the ring; FFIN 1; WAIT).
//
//   The sensor follows the sensor contract (LSM6DSO layout, WHO_AM_I 0x6C).
//   The part is not chosen yet: its configuration (output data rate, range,
//   DRDY on its interrupt pin, latched) belongs in sensor_setup().
//
//   Report: one line per second (samples, windows, last score, error answers,
//   handler cycles per sample and per window, share of the core spent in the
//   handler), then a summary after DURATION_S seconds.
//
//   -DHOP=<n> (default 104), -DDURATION_S=<s> (default 60).

#include "simplyv.h"
#include "io.h"
#include <stdint.h>

#include "../../ae_common/ae_kernel.h"
#include "../../ae_common/nn_coproc.h"
#include "../../ae_common/nn_rm_table.h"
#include "nn_ring.h"
#include "sens.h"

#ifndef HOP
#define HOP 104
#endif
#ifndef DURATION_S
#define DURATION_S 60
#endif
#define RING_LEN     2048u
#define CYCLES_PER_S (20u * 1000u * 1000u)

// Interrupt handler state (.bss is not zeroed: set in main())
static nn_ring_t ring;
static int mirror;
static volatile uint32_t isr_n, isr_idx, isr_next;          // samples, ring index, next window end
static volatile uint32_t isr_windows, isr_errs, isr_last_score;
static volatile uint64_t isr_smp_cyc, isr_win_cyc, isr_nn_cyc; // handler cycles: sample only, window, ops
static volatile uint32_t isr_smp_max, isr_win_max, isr_other;

void _ext_handler(void)
{
    uint32_t t0 = rd_mcycle();
    uint32_t id = plic_claim();
    if (id == PLIC_SENS_INTERRUPT) {
        // The sample: reading it clears DRDY
        int16_t xyz[3];
        sens_read_xyz(xyz);
        sens_ring_put(&ring, mirror, isr_idx, xyz);
        uint32_t n = isr_n + 1;
        isr_n = n;
        isr_idx = isr_idx + 1 == ring.len ? 0 : isr_idx + 1;
        if (n == isr_next) {
            // A window ends with this sample
            uint32_t start = isr_idx >= ring.win ? isr_idx - ring.win : isr_idx + ring.len - ring.win;
            uint32_t c0 = rd_mcycle();
            uint32_t s = nn_ring_window(&ring, start);
            isr_nn_cyc += rd_mcycle() - c0;
            isr_windows++;
            if (NN_IS_ERR(s)) isr_errs++;
            else isr_last_score = s;
            isr_next = n + HOP;
            plic_complete(id);
            uint32_t dt = rd_mcycle() - t0;
            isr_win_cyc += dt;
            if (dt > isr_win_max) isr_win_max = dt;
            return;
        }
    } else {
        isr_other++;
    }
    plic_complete(id);
    uint32_t dt = rd_mcycle() - t0;
    isr_smp_cyc += dt;
    if (dt > isr_smp_max) isr_smp_max = dt;
}

// The sensor's configuration before the stream starts (part-specific; none
// for a sensor that streams on its own)
static void sensor_setup(void)
{
}

static void irq_enable(void)
{
    plic_init();
    plic_configure_set_one(1, PLIC_SENS_INTERRUPT);
    iowrite32(PLIC_INT_ENABLE_CTX0, 1u << PLIC_SENS_INTERRUPT);
    uint32_t meie = MIE_MEIE_MASK;
    __asm__ volatile("csrs mie, %0" :: "r"(meie));
    __asm__ volatile("csrs mstatus, %0" :: "r"(0x8u));
}

static void irq_disable(void)
{
    __asm__ volatile("csrc mstatus, %0" :: "r"(0x8u));
}

// a.bb % of num / den
static void print_pct(uint64_t num, uint64_t den)
{
    uint32_t c = den ? (uint32_t)(num * 10000u / den) : 0;
    printf("%u.%02u %%", c / 100, c % 100);
}

int main(void)
{
    simplyv_init();
    enable_perf_counters();

    printf("\n\r=== Live sensor stream (Quad SPI, DRDY) scored on the co-processor, %s ===\n\r",
           NN_BACKEND_NAME);

    uint32_t id   = nn_info(NN_INFO_RM_ID);
    uint32_t crc  = nn_info(NN_INFO_CRC);
    uint32_t caps = nn_info(NN_INFO_CAPS);
    const nn_rm_t *rm = nn_rm_lookup(id, crc);
    printf("RM_ID 0x%08x  CRC 0x%08x  caps 0x%08x  RM %c\n\r", id, crc, caps, rm ? rm->name : '?');
    if (NN_IS_ERR(caps) || !(caps & NN_CAPS_FEAT)) {
        printf("RM without feature ops\n\r\n\rRESULT: FAIL\n\r");
        return SIMPLYV_ERROR;
    }

    sens_init();
    uint8_t who = sens_read_reg(SENS_WHO_AM_I_REG);
    printf("sensor: WHO_AM_I 0x%02x\n\r", who);
    if (who != SENS_WHO_AM_I) {
        printf("wrong WHO_AM_I (0x%02x expected)\n\r\n\rRESULT: FAIL\n\r", SENS_WHO_AM_I);
        return SIMPLYV_ERROR;
    }
    sensor_setup();

    ring.base = (uint32_t)_peripheral_NNMEM_0_start;
    ring.odd  = (uint32_t)_peripheral_NNMEM_0_start + 0x3000u;
    ring.len  = RING_LEN;
    ring.win  = AE_WINDOW;
    mirror = HOP & 1;
    isr_n = 0; isr_idx = 0; isr_next = AE_WINDOW;
    isr_windows = 0; isr_errs = 0; isr_last_score = 0;
    isr_smp_cyc = 0; isr_win_cyc = 0; isr_nn_cyc = 0;
    isr_smp_max = 0; isr_win_max = 0; isr_other = 0;
    printf("hop %u, ring %u samples%s, %u s\n\r", HOP, ring.len, mirror ? ", mirror" : "", DURATION_S);

    // A sample left from before (DRDY latched) is read by the first interrupt
    irq_enable();

    uint64_t run_cyc = 0;
    uint32_t sec_start = rd_mcycle(), last_n = 0, last_w = 0;
    uint64_t last_busy = 0;
    for (uint32_t sec = 1; sec <= DURATION_S; sec++) {
        while (rd_mcycle() - sec_start < CYCLES_PER_S)
            ;
        sec_start += CYCLES_PER_S;
        run_cyc += CYCLES_PER_S;
        uint32_t n = isr_n, w = isr_windows;
        uint64_t busy = isr_smp_cyc + isr_win_cyc;
        printf("t=%u samples=%u (+%u) windows=%u (+%u) score=%u err=%u load=", sec, n, n - last_n,
               w, w - last_w, isr_last_score, isr_errs);
        print_pct(busy - last_busy, CYCLES_PER_S);
        printf("\n\r");
        last_n = n; last_w = w; last_busy = busy;
    }
    irq_disable();

    uint32_t n = isr_n, w = isr_windows;
    printf("\n\r%u samples, %u windows, error answers %u, other interrupts %u\n\r", n, w, isr_errs,
           isr_other);
    if (n > w)
        printf("CPU cycles per sample: %u in the interrupt handler (max %u)\n\r",
               (uint32_t)(isr_smp_cyc / (n - w)), isr_smp_max);
    if (w)
        printf("CPU cycles per window: %u in the interrupt handler (max %u), %u of them the "
               "co-processor's ops\n\r", (uint32_t)(isr_win_cyc / w), isr_win_max,
               (uint32_t)(isr_nn_cyc / w));
    printf("CPU load while streaming: ");
    print_pct(isr_smp_cyc + isr_win_cyc, run_cyc);
    printf("\n\r");

    int ok = n > 0 && w > 0 && isr_errs == 0;
    printf("\n\rRESULT: %s\n\r", ok ? "PASS" : (n == 0 ? "FAIL (no samples: DRDY never came)" : "FAIL"));
    return ok ? SIMPLYV_OK : SIMPLYV_ERROR;
}
