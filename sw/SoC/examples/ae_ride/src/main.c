// Description:
//   The reference's fault test (deep_ae_param_fault_test() in
//   ~/maintenance_prediction, hop 1) on the NN co-processor: every window of
//   FHI rides 1-10 (healthy) and FHI-BREAK rides 1-10 (faulty), scored from its
//   raw samples (ae_score_window(), ae_window.h) and printed per ride in the
//   reference's format ("Average window error" / "Average window score").
//   FEAT=hls: the RP computes the features (FCLR; FWIN; FFIN 1; WAIT);
//   FEAT=cpu: the core does (extract_features(); WRF2 x 11; RUN; WAIT).
//   BACKEND=apu|axi: custom-0 instructions or NNCTL.
//
//   The 20 rides (228,515 samples, 1.37 MB) do not fit in the 32 KiB NNMEM, so
//   they arrive in chunks over JTAG: sw/host/ae_ride.py cuts every ride into
//   chunks of whole windows, and GDB, stopped at ride_wait_chunk(), restores a
//   chunk into NNMEM and describes it in ride_ctl. The UART (9,600 baud in the
//   bitstream) only carries the report.
//
//   FWIN needs a 4-byte-aligned address and a sample is 6 bytes, so with
//   FEAT=hls a window starting at an odd sample is not addressable in the chunk
//   as loaded. When the chunk has such windows (odd hop), the CPU first writes
//   a second copy of it shifted by one sample into the upper half of NNMEM, and
//   odd windows are read from there. With FEAT=cpu the core reads every window
//   where it lies.
//
//   The error is the integer score (sum |recon - feat| over the 21 Q2.14
//   features) / 2^14, averaged over the ride's windows; sw/host/ae_ride.py
//   compare puts it next to the reference's.

#include "simplyv.h"
#include <stdint.h>

#include "../../ae_common/ae_window.h"

// The odd-sample copy: only FWIN needs it
#ifdef NN_FEAT_CPU
#define ODD_COPY 0
#else
#define ODD_COPY 1
#endif

#define NNMEM_BASE   ((uintptr_t)_peripheral_NNMEM_0_start)
#define NNMEM_BYTES  0x8000u
#define NNMEM_EVEN   NNMEM_BASE                       // the chunk as loaded
#define NNMEM_ODD    (NNMEM_BASE + NNMEM_BYTES / 2)   // the chunk from its sample 1
#define SAMPLE_BYTES 6u
#define MAX_SAMPLES_ODD  ((NNMEM_BYTES / 2) / SAMPLE_BYTES)   // 2,730
#define MAX_SAMPLES_EVEN (NNMEM_BYTES / SAMPLE_BYTES)         // 5,461

#define CMD_END   0u
#define CMD_CHUNK 1u

// Filled by GDB before each return from ride_wait_chunk()
typedef struct {
    uint32_t cmd;        // CMD_CHUNK: a chunk is in NNMEM; CMD_END: no more
    uint32_t set;        // 0 FHI (healthy), 1 FHI-BREAK (faulty)
    uint32_t ride;       // 1..10
    uint32_t last;       // 1: last chunk of the ride
    uint32_t hop;
    uint32_t n_samples;  // samples in the chunk
    uint32_t n_windows;  // windows in the chunk, at 0, hop, 2*hop, ...
} ride_ctl_t;

volatile ride_ctl_t ride_ctl;

// GDB breakpoint: the host loads the next chunk while the core is halted here
__attribute__((noinline, used)) void ride_wait_chunk(void)
{
    __asm__ volatile ("" ::: "memory");
}

// NNMEM_ODD = NNMEM_EVEN from its sample 1 (3 int16 further), word by word
static __attribute__((noinline)) void make_odd_copy(uint32_t n_samples)
{
    volatile uint32_t *e = (volatile uint32_t *)NNMEM_EVEN;
    volatile uint32_t *o = (volatile uint32_t *)NNMEM_ODD;
    uint32_t n_words = (3 * (n_samples - 1) + 1) / 2;
    uint32_t w1 = e[1];
    for (uint32_t j = 0; j < n_words; j++) {
        uint32_t w2 = e[j + 2];
        o[j] = (w1 >> 16) | (w2 << 16);
        w1 = w2;
    }
}

// Window starting at chunk sample k
static inline const int16_t (*window_addr(uint32_t k))[3]
{
    uint32_t a = (ODD_COPY && (k & 1)) ? NNMEM_ODD + SAMPLE_BYTES * (k - 1)
                                       : NNMEM_EVEN + SAMPLE_BYTES * k;
    return (const int16_t (*)[3])a;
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

int main(void)
{
    simplyv_init();
    enable_perf_counters();

    printf("\n\r=== AE fault test over whole rides, co-processor, %s, %s ===\n\r", AE_FEAT_NAME,
           NN_BACKEND_NAME);

    uint32_t caps = nn_info(NN_INFO_CAPS);
    printf("RM_ID 0x%08x  caps 0x%08x\n\r", nn_info(NN_INFO_RM_ID), caps);
    if (!ae_caps_ok(caps)) {
        printf("RM without the ops of this build\n\r\n\rRESULT: FAIL\n\r");
        return SIMPLYV_ERROR;
    }

    uint32_t chunks = 0, windows = 0, errs = 0;
    uint64_t cyc = 0;
    uint64_t ride_sum = 0;
    uint32_t ride_n = 0;
    uint32_t cur_set = 2;

    for (;;) {
        ride_ctl.cmd = CMD_END;
        ride_wait_chunk();
        if (ride_ctl.cmd != CMD_CHUNK) break;

        uint32_t set = ride_ctl.set, ride = ride_ctl.ride, last = ride_ctl.last;
        uint32_t hop = ride_ctl.hop, ns = ride_ctl.n_samples, nw = ride_ctl.n_windows;
        int odd = ODD_COPY && (hop & 1) && nw > 1;
        if (nw == 0 || ns < (nw - 1) * hop + AE_WINDOW ||
            ns > (odd ? MAX_SAMPLES_ODD : MAX_SAMPLES_EVEN)) {
            printf("bad chunk: %u samples, %u windows, hop %u\n\r\n\rRESULT: FAIL\n\r", ns, nw, hop);
            return SIMPLYV_ERROR;
        }
        if (set != cur_set) {
            printf(set ? "Test FHI-BREAK\n\r" : "Test FHI\n\r");
            cur_set = set;
        }

        BARRIER(); uint32_t t0 = rd_mcycle(); BARRIER();
        if (odd) make_odd_copy(ns);
        uint64_t sum = 0;
        for (uint32_t w = 0; w < nw; w++) {
            uint32_t s = ae_score_window(window_addr(w * hop), 0);
            if (NN_IS_ERR(s)) errs++;
            else sum += s;
        }
        BARRIER(); uint32_t t1 = rd_mcycle(); BARRIER();
        cyc += t1 - t0;

        chunks++;
        windows += nw;
        ride_sum += sum;
        ride_n += nw;
        if (last) {
            print_ride(ride, ride_sum, ride_n);
            ride_sum = 0;
            ride_n = 0;
        }
    }

    if (chunks == 0) {
        // Started by gdb_run / board.sh run: nothing fed ride_wait_chunk()
        printf("\n\rno chunks: the rides come from GDB, which must stop at ride_wait_chunk()\n\r"
               "and load them. Start this program with\n\r"
               "  make -C sw/SoC/examples/ae_ride run GDB_PORT=<port>\n\r"
               "or sw/host/ae_ride.sh, not with gdb_run.\n\r\n\rRESULT: FAIL\n\r");
        return SIMPLYV_ERROR;
    }
    printf("\n\r%u windows in %u chunks, %u cycles per window%s\n\r", windows, chunks,
           windows ? (uint32_t)(cyc / windows) : 0, ODD_COPY ? " (odd copy included)" : "");
    printf("error answers %u\n\r\n\r%s\n\r", errs, errs ? "RESULT: FAIL" : "RESULT: PASS");
    return errs ? SIMPLYV_ERROR : SIMPLYV_OK;
}
