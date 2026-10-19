// Description:
//   The reference's fault test (deep_ae_param_fault_test() in
//   ~/maintenance_prediction) on rides that arrive as a sensor stream, with
//   the core reading the sensor itself (step 19): on every DRDY interrupt
//   (PLIC line 7) the core reads the sample through the AXI Quad SPI and
//   stores it into the NNMEM ring, and every hop samples it has the
//   co-processor score the latest window where it lies (FCLR; FWIN, two
//   pieces if it wraps the ring; FFIN 1; WAIT). ae_stream does the same with
//   the sensor DMA (step 17) writing the ring.
//
//   The sensor is the emulator (CTRL.EMU), fed over Ethernet by
//   sw/host/sdma_feed.py --elf <this program>, which also describes each ride
//   in stream_ctl before streaming it: set, ride, samples, hop, and the sum of
//   the ride's window scores (and a position-weighted sum) of the integer
//   reference. Each ride restarts the stream from sample 0, so its windows
//   start at 0, hop, 2 hop, ... as the reference's; odd hops also keep the
//   mirror ring.
//
//   Report: per ride the reference's lines ("Average window error" /
//   "Average window score", as ae_ride_coproc), then windows, OVR (samples the
//   emulator released over one the core had not read), and the CPU cost: the
//   interrupt handler per sample (mean, max), per window (the handler of the
//   sample that ends a window, of which the co-processor's ops), and the
//   share of the core's cycles spent in the handler.

#include "simplyv.h"
#include "io.h"
#include <stdint.h>

#include "../../ae_common/ae_kernel.h"
#include "../../ae_common/nn_coproc.h"
#include "../../ae_common/nn_rm_table.h"
#include "nn_ring.h"
#include "sens.h"

#define ST_READY 0x52454459u   // "REDY": stream_ctl initialised, waiting for the host
#define CMD_NONE 0u
#define CMD_RIDE 1u
#define CMD_END  2u

// Written by the host (sdma_feed.py) through MBUS; the device clears cmd once
// it has taken a ride, sets armed = seq once the stream runs for it and done =
// seq once the ride is reported (as ae_stream)
typedef struct {
    uint32_t state;      // device: ST_READY
    uint32_t cmd;        // host: CMD_RIDE / CMD_END
    uint32_t seq;        // host: ride number in this run, from 1
    uint32_t set;        // 0 FHI (healthy), 1 FHI-BREAK (faulty)
    uint32_t ride;       // 1..10
    uint32_t n_samples;
    uint32_t hop;
    uint32_t exp_sum;    // expected sum of the ride's scores
    uint32_t exp_wsum;   // expected sum of score * (window index + 1), mod 2^32
    uint32_t check;      // exp_* are for this network (nn_rm_reference(); 0: none)
    uint32_t emu_period; // emulator sample period, cycles (0: 416 Hz)
    uint32_t armed;      // device
    uint32_t done;       // device
} stream_ctl_t;

volatile stream_ctl_t stream_ctl;

#define RING_LEN   2048u
#define PERIOD_416 48077u      // 416 Hz at 20 MHz

// Interrupt handler state (.bss is not zeroed: set in main() per ride)
static nn_ring_t ring;
static int mirror;
static volatile uint32_t isr_n, isr_idx, isr_next, isr_hop;     // samples, ring index, next window end
static volatile uint32_t isr_windows, isr_errs, isr_sum, isr_wsum;
static volatile uint64_t isr_score_sum;
static volatile uint64_t isr_smp_cyc, isr_win_cyc, isr_nn_cyc;  // handler cycles: sample only, window, ops
static volatile uint32_t isr_smp_max, isr_win_max;
static volatile uint32_t isr_spurious;

void _ext_handler(void)
{
    uint32_t t0 = rd_mcycle();
    uint32_t id = plic_claim();
    if (id == PLIC_SDMA_INTERRUPT) {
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
            uint32_t w = isr_windows + 1;
            isr_windows = w;
            if (NN_IS_ERR(s)) isr_errs++;
            else {
                isr_sum += s;
                isr_wsum += s * w;          // w = window index + 1
                isr_score_sum += s;
            }
            isr_next = n + isr_hop;
            plic_complete(id);
            uint32_t dt = rd_mcycle() - t0;
            isr_win_cyc += dt;
            if (dt > isr_win_max) isr_win_max = dt;
            return;
        }
    } else {
        isr_spurious++;
    }
    plic_complete(id);
    uint32_t dt = rd_mcycle() - t0;
    isr_smp_cyc += dt;
    if (dt > isr_smp_max) isr_smp_max = dt;
}

// "%f" of num / den, 6 decimals, rounded (tinyio has no float)
static void print_ratio(uint64_t num, uint64_t den)
{
    uint64_t micro = (num * 1000000u + den / 2) / den;
    printf("%u.%06u", (uint32_t)(micro / 1000000u), (uint32_t)(micro % 1000000u));
}

// The reference's get_sample_error() lines for one ride
static void print_ride(uint32_t ride, uint64_t sum, uint32_t n)
{
    uint64_t den = (uint64_t)n << AE_FEAT_SHIFT;   // error = sum / den
    printf("%u Average window error: ", ride);
    print_ratio(sum, den);
    printf("\n\rAverage window score: ");
    print_ratio(100 * den, den + sum);              // 100 / (1 + error)
    printf("\n\r");
}

static void irq_enable(void)
{
    plic_init();
    plic_configure_set_one(1, PLIC_SDMA_INTERRUPT);
    iowrite32(PLIC_INT_ENABLE_CTX0, 1u << PLIC_SDMA_INTERRUPT);
    uint32_t meie = MIE_MEIE_MASK;
    __asm__ volatile("csrs mie, %0" :: "r"(meie));
    __asm__ volatile("csrs mstatus, %0" :: "r"(0x8u));
}

int main(void)
{
    simplyv_init();
    enable_perf_counters();
    stream_ctl.cmd = CMD_NONE;
    stream_ctl.armed = 0;
    stream_ctl.done = 0;

    printf("\n\r=== AE fault test on streamed rides: the core reads the sensor (Quad SPI) + "
           "co-processor, %s ===\n\r", NN_BACKEND_NAME);

    uint32_t id   = nn_info(NN_INFO_RM_ID);
    uint32_t crc  = nn_info(NN_INFO_CRC);
    uint32_t caps = nn_info(NN_INFO_CAPS);
    const nn_rm_t *rm = nn_rm_lookup(id, crc);
    printf("RM_ID 0x%08x  CRC 0x%08x  caps 0x%08x  RM %c\n\r", id, crc, caps, rm ? rm->name : '?');
    if (NN_IS_ERR(caps) || !(caps & NN_CAPS_FEAT)) {
        printf("RM without feature ops\n\r\n\rRESULT: FAIL\n\r");
        return SIMPLYV_ERROR;
    }
    int checked = nn_rm_reference(rm) != 0;  // the host's reference must be its network

    // The emulator's slave, and the sensor through the Quad SPI
    if (!sens_emu_probe()) {
        printf("no sensor emulator slave (STATUS %08x; a sensor DMA build?)\n\r\n\rRESULT: FAIL\n\r",
               SENS_EMU[SENS_EMU_STATUS]);
        return SIMPLYV_ERROR;
    }
    SENS_EMU[SENS_EMU_CTRL] = SENS_EMU_CTRL_EMU;
    SENS_EMU[SENS_EMU_LEVEL] = 1;                   // flush
    sens_init();
    uint32_t c0 = rd_mcycle();
    uint8_t who = sens_read_reg(SENS_WHO_AM_I_REG);
    uint32_t c1 = rd_mcycle();
    printf("sensor emulator: STATUS %08x, WHO_AM_I 0x%02x through the Quad SPI (%u cycles)\n\r",
           SENS_EMU[SENS_EMU_STATUS], who, c1 - c0);
    if (who != SENS_WHO_AM_I) {
        printf("wrong WHO_AM_I (0x%02x expected)\n\r\n\rRESULT: FAIL\n\r", SENS_WHO_AM_I);
        return SIMPLYV_ERROR;
    }

    ring.base = (uint32_t)_peripheral_NNMEM_0_start;
    ring.odd  = (uint32_t)_peripheral_NNMEM_0_start + 0x3000u;
    ring.len  = RING_LEN;
    ring.win  = AE_WINDOW;
    isr_spurious = 0;
    irq_enable();

    uint32_t rides = 0, windows = 0, served = 0, ovr = 0, bad = 0, unchecked = 0, errs = 0, lost = 0;
    uint64_t smp_cyc = 0, win_cyc = 0, nn_cyc = 0, busy_cyc = 0, run_cyc = 0;
    uint32_t smp_max = 0, win_max = 0, n_smp = 0, cur_set = 2, hop0 = 0;
    stream_ctl.state = ST_READY;

    for (;;) {
        while (stream_ctl.cmd == CMD_NONE)
            ;
        if (stream_ctl.cmd != CMD_RIDE) break;
        uint32_t seq = stream_ctl.seq, set = stream_ctl.set, ride = stream_ctl.ride;
        uint32_t ns = stream_ctl.n_samples, hop = stream_ctl.hop;
        uint32_t period = stream_ctl.emu_period ? stream_ctl.emu_period : PERIOD_416;
        stream_ctl.cmd = CMD_NONE;
        if (ns < AE_WINDOW || hop == 0) {
            printf("bad ride: %u samples, hop %u\n\r\n\rRESULT: FAIL\n\r", ns, hop);
            return SIMPLYV_ERROR;
        }
        uint32_t nw = (ns - AE_WINDOW) / hop + 1;
        if (set != cur_set) {
            printf(set ? "Test FHI-BREAK\n\r" : "Test FHI\n\r");
            cur_set = set;
        }
        if (!hop0) {
            hop0 = hop;
            printf("hop %u, %u Hz emulator (period %u cycles), ring %u samples%s\n\r", hop,
                   (20000000u + period / 2) / period, period, ring.len, (hop & 1) ? ", mirror" : "");
        }

        // Ride: restart the stream from sample 0; the host pushes once armed
        SENS_EMU[SENS_EMU_CTRL] = SENS_EMU_CTRL_EMU;    // stopped: DRDY low
        SENS_EMU[SENS_EMU_LEVEL] = 1;
        SENS_EMU[SENS_EMU_PERIOD] = period;
        mirror = hop & 1;
        isr_n = 0; isr_idx = 0; isr_next = AE_WINDOW; isr_hop = hop;
        isr_windows = 0; isr_errs = 0; isr_sum = 0; isr_wsum = 0; isr_score_sum = 0;
        isr_smp_cyc = 0; isr_win_cyc = 0; isr_nn_cyc = 0; isr_smp_max = 0; isr_win_max = 0;
        SENS_EMU[SENS_EMU_CTRL] = SENS_EMU_CTRL_EMU | SENS_EMU_CTRL_EN;   // EN 0 -> 1 clears the counters
        uint32_t t_start = rd_mcycle();
        uint64_t t_acc = 0;                         // mcycle is 32-bit here: accumulate
        stream_ctl.armed = seq;

        // Every sample released, then the last one read (or lost)
        uint32_t t = t_start;
        while (SENS_EMU[SENS_EMU_SAMPLE_CNT] < ns) {
            uint32_t u = rd_mcycle();
            t_acc += u - t;
            t = u;
        }
        uint32_t t_last = rd_mcycle();
        while (isr_n < ns && rd_mcycle() - t_last < 4 * period)
            ;
        uint32_t u = rd_mcycle();
        t_acc += u - t;
        uint32_t o  = SENS_EMU[SENS_EMU_OVR];
        uint32_t sc = SENS_EMU[SENS_EMU_SAMPLE_CNT];
        SENS_EMU[SENS_EMU_CTRL] = SENS_EMU_CTRL_EMU;

        print_ride(ride, isr_score_sum, isr_windows);
        if (o || isr_windows != nw || isr_n != ns || sc != ns)
            printf("  ride %u: %u of %u windows, OVR %u, %u read of %u samples (%u released)\n\r",
                   ride, isr_windows, nw, o, isr_n, ns, sc);
        if (stream_ctl.check != nn_rm_reference(rm) || !checked) unchecked++;
        else if (isr_sum != stream_ctl.exp_sum || isr_wsum != stream_ctl.exp_wsum) {
            bad++;
            printf("  ride %u: sum %u (exp %u) wsum %u (exp %u)\n\r", ride, isr_sum,
                   stream_ctl.exp_sum, isr_wsum, stream_ctl.exp_wsum);
        }
        rides++;
        windows += nw;
        served += isr_windows;
        ovr += o;
        lost += ns - isr_n;
        errs += isr_errs;
        n_smp += isr_n;
        smp_cyc += isr_smp_cyc;
        win_cyc += isr_win_cyc;
        nn_cyc += isr_nn_cyc;
        busy_cyc += isr_smp_cyc + isr_win_cyc;
        run_cyc += t_acc;
        if (isr_smp_max > smp_max) smp_max = isr_smp_max;
        if (isr_win_max > win_max) win_max = isr_win_max;
        stream_ctl.done = seq;
    }

    printf("\n\r%u rides, %u windows, %u scored, OVR %u, samples lost %u, error answers %u\n\r",
           rides, windows, served, ovr, lost, errs);
    if (n_smp > served)
        printf("CPU cycles per sample: %u in the interrupt handler (max %u)\n\r",
               (uint32_t)(smp_cyc / (n_smp - served)), smp_max);
    if (served)
        printf("CPU cycles per window: %u in the interrupt handler (max %u), %u of them the "
               "co-processor's ops\n\r", (uint32_t)(win_cyc / served), win_max,
               (uint32_t)(nn_cyc / served));
    if (run_cyc)
        printf("CPU load while streaming: %u.%02u %% (%u of %u Mcycles in the handler)\n\r",
               (uint32_t)(busy_cyc * 100 / run_cyc), (uint32_t)(busy_cyc * 10000 / run_cyc % 100),
               (uint32_t)(busy_cyc / 1000000u), (uint32_t)(run_cyc / 1000000u));
    if (isr_spurious) printf("other interrupts: %u\n\r", isr_spurious);
    int ok = rides > 0 && served == windows && ovr == 0 && lost == 0 && errs == 0;
    if (!checked || unchecked) {
        printf("%s: scores not checked\n\r\n\rRESULT: %s\n\r",
               checked ? "host reference is not this RM's network" : "no integer reference for this RM",
               ok ? "DONE" : "FAIL");
        return ok ? SIMPLYV_OK : SIMPLYV_ERROR;
    }
    ok = ok && bad == 0;
    printf("rides matching the integer reference: %u of %u\n\r", rides - bad, rides);
    printf("\n\r%s\n\r", ok ? "RESULT: PASS (bit-exact)" : "RESULT: FAIL");
    return ok ? SIMPLYV_OK : SIMPLYV_ERROR;
}
