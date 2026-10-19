// Description:
//   The reference's fault test (deep_ae_param_fault_test() in
//   ~/maintenance_prediction) on rides that arrive as a sensor stream
//   (step 17): the sensor DMA writes every sample into a ring in NNMEM, and
//   on its interrupt the CPU only has the co-processor score the latest
//   window where it lies (FCLR; FWIN, two pieces if it wraps the ring;
//   FFIN 1; WAIT). No sample passes through the CPU.
//
//   The sensor is the DMA's built-in emulator (CTRL.EMU), fed over Ethernet
//   by sw/host/sdma_feed.py, which also describes each ride in stream_ctl
//   before streaming it: set, ride, samples, hop, and the sum of the ride's
//   window scores (and a position-weighted sum) of the integer reference
//   when the host model is RM A's network. Each ride restarts the stream
//   from sample 0, so its windows start at 0, hop, 2 hop, ... as the
//   reference's; odd hops use the DMA's mirror ring.
//
//   Report: per ride the reference's lines ("Average window error" /
//   "Average window score", as ae_ride_coproc), then windows, MISSED (windows
//   the CPU was too late for), and the CPU cycles per window (interrupt
//   handler, of which the co-processor's ops).

#include "simplyv.h"
#include "io.h"
#include <stdint.h>

#include "../../ae_common/ae_kernel.h"
#include "../../ae_common/nn_coproc.h"
#include "../../ae_common/nn_rm_table.h"
#include "sdma.h"

#define ST_READY 0x52454459u   // "REDY": stream_ctl initialised, waiting for the host
#define CMD_NONE 0u
#define CMD_RIDE 1u
#define CMD_END  2u

// Written by the host (sdma_feed.py) through MBUS; the device clears cmd once
// it has taken a ride, sets armed = seq once the DMA runs for it and done =
// seq once the ride is reported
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

// Interrupt handler state (.bss is not zeroed: set in ride_begin())
static sdma_cfg_t cfg;
static volatile uint32_t isr_served, isr_last_cnt, isr_errs;
static volatile uint32_t isr_sum, isr_wsum;
static volatile uint64_t isr_score_sum;
static volatile uint64_t isr_cyc, isr_nn_cyc;
static volatile uint32_t isr_max_cyc;

void _ext_handler(void)
{
    uint32_t t0 = rd_mcycle();
    uint32_t id = plic_claim();
    if (id == PLIC_SDMA_INTERRUPT) {
        // Clear first: a window produced while this one is scored raises it again
        SDMA[SDMA_IRQ] = 1;
        uint32_t cnt = SDMA[SDMA_WIN_CNT];
        uint32_t idx = SDMA[SDMA_WIN_IDX];
        if (cnt != isr_last_cnt) {
            uint32_t c0 = rd_mcycle();
            uint32_t s = sdma_window(&cfg, idx);
            uint32_t c1 = rd_mcycle();
            if (NN_IS_ERR(s)) isr_errs++;
            else {
                isr_sum += s;
                isr_wsum += s * cnt;      // cnt = window index + 1
                isr_score_sum += s;
            }
            isr_served++;
            isr_last_cnt = cnt;
            isr_nn_cyc += c1 - c0;
        }
    }
    plic_complete(id);
    uint32_t dt = rd_mcycle() - t0;
    isr_cyc += dt;
    if (dt > isr_max_cyc) isr_max_cyc = dt;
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

    printf("\n\r=== AE fault test on streamed rides: sensor DMA + co-processor, %s ===\n\r",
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
    int checked = nn_rm_reference(rm) != 0;  // the host's reference must be its network

    // The DMA and its sensor: WHO_AM_I through the pass-through
    if (!sdma_probe()) {
        printf("no sensor DMA (STATUS %08x)\n\r\n\rRESULT: FAIL\n\r", SDMA[SDMA_STATUS]);
        return SIMPLYV_ERROR;
    }
    sdma_default_cfg(&cfg);
    sdma_stop();
    if (!(SDMA[SDMA_STATUS] & SDMA_ST_EMU)) {
        printf("sensor emulator not built in\n\r\n\rRESULT: FAIL\n\r");
        return SIMPLYV_ERROR;
    }
    SDMA[SDMA_CTRL] = SDMA_CTRL_EMU;
    SDMA[SDMA_EMU_LEVEL] = 1;                       // flush
    uint8_t who = sdma_sens_read(SDMA_SENS_WHO_AM_I_REG, cfg.spi_div, cfg.spi_samp);
    printf("sensor DMA: STATUS %08x, emulator WHO_AM_I 0x%02x\n\r", SDMA[SDMA_STATUS], who);
    if (who != SDMA_SENS_WHO_AM_I) {
        printf("wrong WHO_AM_I (0x%02x expected)\n\r\n\rRESULT: FAIL\n\r", SDMA_SENS_WHO_AM_I);
        return SIMPLYV_ERROR;
    }

    isr_last_cnt = 0;
    irq_enable();

    uint32_t rides = 0, windows = 0, served = 0, missed = 0, bad = 0, unchecked = 0, errs = 0;
    uint64_t cyc = 0, nn_cyc = 0;
    uint32_t max_cyc = 0, cur_set = 2, hop0 = 0;
    stream_ctl.state = ST_READY;

    for (;;) {
        while (stream_ctl.cmd == CMD_NONE)
            ;
        if (stream_ctl.cmd != CMD_RIDE) break;
        uint32_t seq = stream_ctl.seq, set = stream_ctl.set, ride = stream_ctl.ride;
        uint32_t ns = stream_ctl.n_samples, hop = stream_ctl.hop;
        uint32_t period = stream_ctl.emu_period ? stream_ctl.emu_period : cfg.period;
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
                   (20000000u + period / 2) / period, period, cfg.ring_len,
                   (hop & 1) ? ", mirror" : "");
        }

        // Ride: restart the stream; the host pushes the samples once armed
        isr_served = 0; isr_last_cnt = 0; isr_errs = 0;
        isr_sum = 0; isr_wsum = 0; isr_score_sum = 0;
        isr_cyc = 0; isr_nn_cyc = 0; isr_max_cyc = 0;
        cfg.hop    = hop;
        cfg.mirror = hop & 1;
        cfg.ctrl   = SDMA_CTRL_EMU;
        SDMA[SDMA_EMU_PERIOD] = period;
        if (sdma_start(&cfg)) {
            printf("sdma_start: bad configuration\n\r\n\rRESULT: FAIL\n\r");
            return SIMPLYV_ERROR;
        }
        stream_ctl.armed = seq;

        while (isr_last_cnt < nw && !(SDMA[SDMA_STATUS] & SDMA_ST_ERR))
            ;
        uint32_t st = SDMA[SDMA_STATUS];
        uint32_t m  = SDMA[SDMA_MISSED];
        uint32_t sc = SDMA[SDMA_SAMPLE_CNT];
        sdma_stop();

        print_ride(ride, isr_score_sum, isr_served);
        if (st & (SDMA_ST_ERR | SDMA_ST_OVR) || m || isr_served != nw || sc != ns)
            printf("  ride %u: STATUS %08x, %u of %u windows, MISSED %u, %u of %u samples\n\r",
                   ride, st, isr_served, nw, m, sc, ns);
        if (stream_ctl.check != nn_rm_reference(rm) || !checked) unchecked++;
        else if (isr_sum != stream_ctl.exp_sum || isr_wsum != stream_ctl.exp_wsum) {
            bad++;
            printf("  ride %u: sum %u (exp %u) wsum %u (exp %u)\n\r", ride, isr_sum,
                   stream_ctl.exp_sum, isr_wsum, stream_ctl.exp_wsum);
        }
        rides++;
        windows += nw;
        served += isr_served;
        missed += m + (st & SDMA_ST_ERR ? 1 : 0);
        errs += isr_errs;
        cyc += isr_cyc;
        nn_cyc += isr_nn_cyc;
        if (isr_max_cyc > max_cyc) max_cyc = isr_max_cyc;
        stream_ctl.done = seq;
    }

    printf("\n\r%u rides, %u windows, %u scored, MISSED %u, error answers %u\n\r", rides, windows,
           served, missed, errs);
    if (served)
        printf("CPU cycles per window: %u in the interrupt handler (max %u), %u of them the "
               "co-processor's ops\n\r", (uint32_t)(cyc / served), max_cyc, (uint32_t)(nn_cyc / served));
    int ok = rides > 0 && served == windows && missed == 0 && errs == 0;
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
