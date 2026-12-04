// Description:
//   Live sensor stream scored on the NN co-processor, ride by ride. The sensor
//   on Pmod JB (an STM32 Nucleo playing an LSM6DSO, sw/stm32_sensemu/, fed by
//   sw/host/sensor_emu_stream.py) raises DRDY (PLIC line 7) for every sample. The
//   core reads the sample through the AXI Quad SPI (sens.h), stores it into
//   the NNMEM ring (nn_ring.h; with the mirror ring for odd hops), and every
//   HOP samples, once a whole window is in, has the co-processor score the
//   latest window where it lies (FCLR; FWIN, two pieces if it wraps; FFIN 1;
//   WAIT).
//
//   Rides are separated by a pause in the stream: no DRDY for GAP_MS closes
//   the ride (the Nucleo pauses GAP_MS_NUCLEO = 1 s between rides), prints its
//   mean window error in the reference's format, and starts the next ride on
//   an empty window. Rides 1..HEALTHY_RIDES are healthy (FHI), the rest faulty
//   (FHI-BREAK), as the streamer sends them by default. After RIDES rides the
//   report says whether the two sets are separated: every healthy ride's mean
//   error below every faulty ride's.
//
//   The log also fits sw/host/ae_ride_ref.py compare (hop 1 reference).
//
//   -DHOP=<n> (default 104), -DRIDES=<n> (20), -DHEALTHY_RIDES=<n> (10),
//   -DGAP_MS=<ms> (300).

#include "simplyv.h"
#include "io.h"
#include <stdint.h>

#include "../../ae_common/ae_kernel.h"
#include "../../ae_common/nn_coproc.h"
#include "nn_ring.h"
#include "sens.h"

#ifndef HOP
#define HOP 104
#endif
#ifndef RIDES
#define RIDES 20
#endif
#ifndef HEALTHY_RIDES
#define HEALTHY_RIDES 10
#endif
#ifndef GAP_MS
#define GAP_MS 300
#endif
#define RING_LEN     2048u
#define CYCLES_PER_S (MBUS_FREQ_MHz * 1000u * 1000u)   // core clock (simplyv_conf.h)
#define GAP_CYC      (GAP_MS * (CYCLES_PER_S / 1000u))

// Interrupt handler state (.bss is not zeroed: set in ride_reset())
static nn_ring_t ring;
static int mirror;
static volatile uint32_t isr_n, isr_idx, isr_next;   // samples, ring index, next window end
static volatile uint32_t isr_windows, isr_errs, isr_last_t, isr_other;
static volatile uint64_t isr_sum;                     // scores of the ride's windows
static volatile uint64_t isr_cyc;                     // handler cycles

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
            uint32_t s = nn_ring_window(&ring, start);
            isr_windows++;
            if (NN_IS_ERR(s)) isr_errs++;
            else isr_sum += s;
            isr_next = n + HOP;
        }
        isr_last_t = t0;
    } else {
        isr_other++;
    }
    plic_complete(id);
    isr_cyc += rd_mcycle() - t0;
}

static void irq_enable(void)
{
    __asm__ volatile("csrs mstatus, %0" :: "r"(0x8u));
}

static void irq_disable(void)
{
    __asm__ volatile("csrc mstatus, %0" :: "r"(0x8u));
}

static void irq_setup(void)
{
    plic_init();
    plic_configure_set_one(1, PLIC_SENS_INTERRUPT);
    iowrite32(PLIC_INT_ENABLE_CTX0, 1u << PLIC_SENS_INTERRUPT);
    uint32_t meie = MIE_MEIE_MASK;
    __asm__ volatile("csrs mie, %0" :: "r"(meie));
}

// A new ride: empty ring, first window after AE_WINDOW samples
static void ride_reset(void)
{
    isr_n = 0; isr_idx = 0; isr_next = AE_WINDOW;
    isr_windows = 0; isr_sum = 0;
}

// "%f" of num / den, 6 decimals, rounded (tinyio has no float)
static void print_ratio(uint64_t num, uint64_t den)
{
    uint64_t micro = (num * 1000000u + den / 2) / den;
    printf("%u.%06u", (uint32_t)(micro / 1000000u), (uint32_t)(micro % 1000000u));
}

static void print_micro(uint32_t v)
{
    printf("%u.%06u", v / 1000000u, v % 1000000u);
}

int main(void)
{
    simplyv_init();
    enable_perf_counters();

    printf("\n\r=== Live sensor rides (Quad SPI, DRDY) scored on the co-processor, %s ===\n\r",
           NN_BACKEND_NAME);

    uint32_t caps = nn_info(NN_INFO_CAPS);
    printf("RM_ID 0x%08x  caps 0x%08x\n\r", nn_info(NN_INFO_RM_ID), caps);
    if (NN_IS_ERR(caps) || !(caps & NN_CAPS_FEAT)) {
        printf("RM without feature ops\n\r\n\rRESULT: FAIL\n\r");
        return SIMPLYV_ERROR;
    }

    sens_init();
    uint8_t who = sens_read_reg(SENS_WHO_AM_I_REG);
    printf("sensor: WHO_AM_I 0x%02x\n\r", who);
    if (who != SENS_WHO_AM_I) {
        printf("wrong WHO_AM_I (0x%02x expected): check the Pmod JB wiring and that the Nucleo\n\r"
               "is idle (start this program before sw/host/sensor_emu_stream.py)\n\r\n\rRESULT: FAIL\n\r",
               SENS_WHO_AM_I);
        return SIMPLYV_ERROR;
    }

    ring.base = (uint32_t)_peripheral_NNMEM_0_start;
    ring.odd  = (uint32_t)_peripheral_NNMEM_0_start + 0x3000u;
    ring.len  = RING_LEN;
    ring.win  = AE_WINDOW;
    mirror = HOP & 1;
    ride_reset();
    isr_errs = 0; isr_other = 0; isr_cyc = 0;
    printf("hop %u, ring %u samples%s, %u rides (1-%u healthy), ride gap %u ms\n\r",
           HOP, ring.len, mirror ? ", mirror" : "", RIDES, HEALTHY_RIDES, GAP_MS);
    printf("waiting for the stream (sw/host/sensor_emu_stream.py)\n\r");

    // A sample left from before (DRDY latched) is read by the first interrupt
    irq_setup();
    irq_enable();

    uint32_t mean[RIDES];            // per ride: mean window error, x 1e6
    uint32_t total_n = 0, total_w = 0;
    uint64_t busy_cyc = 0, run_cyc = 0;
    for (uint32_t ride = 1; ride <= RIDES; ride++) {
        // The ride starts with its first sample...
        while (isr_n == 0)
            ;
        uint32_t t_start = isr_last_t;
        // ...and ends GAP_MS after its last one
        for (;;) {
            uint32_t t = rd_mcycle();
            if ((int32_t)(t - isr_last_t) > (int32_t)GAP_CYC)
                break;
        }
        irq_disable();
        uint32_t n = isr_n, w = isr_windows, t_end = isr_last_t;
        uint64_t sum = isr_sum, cyc = isr_cyc;
        ride_reset();
        irq_enable();

        if (ride == 1) printf("Test FHI\n\r");
        if (ride == HEALTHY_RIDES + 1) printf("Test FHI-BREAK\n\r");
        uint32_t span = t_end - t_start;
        printf("ride %u: %u samples, %u windows, %u Hz\n\r", ride, n, w,
               span ? (uint32_t)((uint64_t)(n - 1) * CYCLES_PER_S / span) : 0);
        if (w) {
            uint64_t den = (uint64_t)w << AE_FEAT_SHIFT;   // error = sum / den
            mean[ride - 1] = (uint32_t)((sum * 1000000u + den / 2) / den);
            printf("%u Average window error: ", ride);
            print_ratio(sum, den);
            printf("\n\rAverage window score: ");
            print_ratio(100 * den, den + sum);              // 100 / (1 + error)
            printf("\n\r");
        } else {
            mean[ride - 1] = 0;
            printf("%u no window (ride shorter than %u samples)\n\r", ride, AE_WINDOW);
        }
        total_n += n;
        total_w += w;
        busy_cyc = cyc;
        run_cyc += span;
    }
    irq_disable();

    printf("\n\r%u samples, %u windows, error answers %u, other interrupts %u\n\r",
           total_n, total_w, isr_errs, isr_other);
    printf("CPU load while streaming: ");
    print_ratio(100 * busy_cyc, run_cyc ? run_cyc : 1);
    printf(" %%\n\r");

    // Separation: every healthy ride's mean error below every faulty ride's
    uint32_t hmax = 0, fmin = 0xFFFFFFFFu;
    for (uint32_t r = 0; r < RIDES; r++) {
        if (r < HEALTHY_RIDES) { if (mean[r] > hmax) hmax = mean[r]; }
        else if (mean[r] < fmin) fmin = mean[r];
    }
    int sep = HEALTHY_RIDES > 0 && HEALTHY_RIDES < RIDES && hmax < fmin;
    printf("healthy max ");
    print_micro(hmax);
    printf(", faulty min ");
    print_micro(fmin);
    printf(", margin %s", sep ? "+" : "-");
    print_micro(sep ? fmin - hmax : hmax - fmin);
    printf("\n\rrides %sseparated\n\r", sep ? "" : "NOT ");

    int ok = sep && isr_errs == 0;
    printf("\n\rRESULT: %s\n\r", ok ? "PASS" : "FAIL");
    return ok ? SIMPLYV_OK : SIMPLYV_ERROR;
}
