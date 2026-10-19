// Description:
//   The reference's fault test (deep_ae_param_fault_test() in
//   ~/maintenance_prediction, hop 1) on the NN co-processor: every window of
//   FHI rides 1-10 (healthy) and FHI-BREAK rides 1-10 (faulty), scored from its
//   raw samples with FCLR; FWIN; FFIN 1; WAIT, and printed per ride in the
//   reference's format ("Average window error" / "Average window score").
//
//   The 20 rides (228,515 samples, 1.37 MB) do not fit in the 32 KiB NNMEM, so
//   they arrive in chunks over JTAG: sw/host/ae_ride_coproc.py cuts every ride
//   into chunks of whole windows, and GDB, stopped at ride_wait_chunk(),
//   restores a chunk into NNMEM and describes it in ride_ctl. The UART
//   (9,600 baud in the bitstream) only carries the report.
//
//   FWIN needs a 4-byte-aligned address and a sample is 6 bytes, so a window
//   starting at an odd sample is not addressable in the chunk as loaded. When
//   the chunk has such windows (odd hop), the CPU first writes a second copy of
//   it shifted by one sample into the upper half of NNMEM, and odd windows are
//   read from there.
//
//   The error is the integer score (sum |recon - feat| over the 21 Q2.14
//   features) / 2^14, averaged over the ride's windows; for the same network
//   the reference's float error is within a fraction of a percent. When the
//   host's model is the one RM A carries (weights_i12.h), each chunk's sum of
//   scores and a position-weighted sum are checked against the integer
//   reference (the reference's fixed_features + int_forward), which the RTL
//   equals bit for bit. Otherwise (e.g. after main.py retrained the model) the
//   host clears ride_ctl.check and the scores are only reported.

#include "simplyv.h"
#include <stdint.h>

#include "../../ae_common/ae_kernel.h"
#include "../../ae_common/nn_coproc.h"
#include "../../ae_common/nn_rm_table.h"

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
    uint32_t exp_sum;    // expected sum of the chunk's scores
    uint32_t exp_wsum;   // expected sum of score * (window index + 1), mod 2^32
    uint32_t check;      // exp_* are for this network (nn_rm_reference(); 0: none)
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

static inline uint32_t window_addr(uint32_t k)
{
    return (k & 1) ? NNMEM_ODD + SAMPLE_BYTES * (k - 1) : NNMEM_EVEN + SAMPLE_BYTES * k;
}

static uint32_t score_window(uint32_t addr)
{
    uint32_t r = NN_OP(NN_OP_FCLR, 0, 0);
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_FWIN, addr, AE_WINDOW);
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_FFIN, 1, 0);
    if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_WAIT, 0, 0);
    return r;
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

    printf("\n\r=== AE fault test over whole rides, co-processor, %s ===\n\r", NN_BACKEND_NAME);

    uint32_t id   = nn_info(NN_INFO_RM_ID);
    uint32_t crc  = nn_info(NN_INFO_CRC);
    uint32_t caps = nn_info(NN_INFO_CAPS);
    const nn_rm_t *rm = nn_rm_lookup(id, crc);
    printf("RM_ID 0x%08x  CRC 0x%08x  caps 0x%08x  RM %c\n\r", id, crc, caps, rm ? rm->name : '?');
    if (NN_IS_ERR(caps) || !(caps & NN_CAPS_FEAT)) {
        printf("RM without feature ops\n\r\n\rRESULT: FAIL\n\r");
        return SIMPLYV_ERROR;
    }
    // The host's integer reference must be this RM's network (nn_rm_reference())
    int checked = nn_rm_reference(rm) != 0;
    uint32_t unchecked_chunks = 0;

    uint32_t chunks = 0, windows = 0, bad_chunks = 0, errs = 0;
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
        int odd = (hop & 1) && nw > 1;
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
        uint32_t sum = 0, wsum = 0;
        for (uint32_t w = 0; w < nw; w++) {
            uint32_t s = score_window(window_addr(w * hop));
            if (NN_IS_ERR(s)) errs++;
            sum  += s;
            wsum += s * (w + 1);
        }
        BARRIER(); uint32_t t1 = rd_mcycle(); BARRIER();
        cyc += t1 - t0;

        if (ride_ctl.check != nn_rm_reference(rm)) unchecked_chunks++;
        else if (checked && (sum != ride_ctl.exp_sum || wsum != ride_ctl.exp_wsum)) {
            bad_chunks++;
            printf("chunk %u (set %u ride %u): sum %u (exp %u) wsum %u (exp %u)\n\r", chunks, set,
                   ride, sum, ride_ctl.exp_sum, wsum, ride_ctl.exp_wsum);
        }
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
               "  make -C sw/SoC/examples/ae_ride_coproc run GDB_PORT=<port>\n\r"
               "or sw/host/ae_ride_coproc.sh, not with gdb_run.\n\r\n\rRESULT: FAIL\n\r");
        return SIMPLYV_ERROR;
    }
    printf("\n\r%u windows in %u chunks, %u cycles per window (odd copy included)\n\r", windows,
           chunks, windows ? (uint32_t)(cyc / windows) : 0);
    if (!checked || unchecked_chunks) {
        printf("%s: scores not checked\n\r\n\rRESULT: DONE\n\r",
               checked ? "host reference is not this RM's network" : "no integer reference for this RM");
        return errs ? SIMPLYV_ERROR : SIMPLYV_OK;
    }
    int ok = windows > 0 && bad_chunks == 0 && errs == 0;
    printf("chunks matching the integer reference: %u of %u, error answers %u\n\r",
           chunks - bad_chunks, chunks, errs);
    printf("\n\r%s\n\r", ok ? "RESULT: PASS (bit-exact)" : "RESULT: FAIL");
    return ok ? SIMPLYV_OK : SIMPLYV_ERROR;
}
