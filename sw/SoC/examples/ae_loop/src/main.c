// Description:
//   Swap monitor for the NN co-processor. Scores the 8 golden windows from
//   their raw samples in NNMEM in a loop for DURATION_S seconds and prints one
//   line per second:
//     t=<s> id=<RM_ID> ok=<n> bad=<n> decoupled=<n> no_rm=<n> timeout=<n> err=<n>
//   ok/bad: the score equals / differs from the core's own (extract_features()
//   + qn_infer(), computed once at the start: the network of RMs F and Q);
//   decoupled/no_rm/timeout: NN_ERR_DECOUPLED / NN_ERR_NO_RM / NN_ERR_TIMEOUT
//   answers; err: any other error.
//   The CPU never waits on the RP for long, so the program keeps running while
//   the host decouples or reconfigures it (make coproc_decouple, program_partial).
//   Start it with `make start` (see the Makefile) so that OpenOCD can release
//   the cable.
//
//   FEAT=hls: FCLR; FWIN; FFIN 1; WAIT. FEAT=cpu: extract_features() on the
//   core, then WRF2 x 11; RUN; WAIT. Either way every answer is checked and a
//   window stops at the first error (ae_score_window_checked()), so a window
//   that spans a swap counts as an error, never as a wrong result.
//   BACKEND=apu|axi: custom-0 instructions or NNCTL.

#include "simplyv.h"
#include <stdint.h>

#include "../../ae_common/ae_window.h"

#ifndef DURATION_S
#define DURATION_S 300
#endif
#define CYCLES_PER_S (MBUS_FREQ_MHz * 1000u * 1000u)   // core clock (simplyv_conf.h)

int main(void) {
  simplyv_init();
  enable_perf_counters();

  // Raw windows into NNMEM (static, so they survive every swap), and the
  // scores the RM must answer
  int16_t (*raw)[AE_WINDOW][3] = (int16_t (*)[AE_WINDOW][3])_peripheral_NNMEM_0_start;
  int32_t exp[AE_GOLDEN_N];
  for (int g = 0; g < AE_GOLDEN_N; g++) {
    for (int i = 0; i < AE_WINDOW; i++)
      for (int a = 0; a < 3; a++) raw[g][i][a] = ae_golden_raw[g][i][a];
    extract_features(ae_golden_raw[g]);
    qn_infer();
    exp[g] = cpu_score();
  }
  printf("\n\r=== NN co-processor swap monitor, %s, %s, %u s ===\n\r", NN_BACKEND_NAME,
         AE_FEAT_NAME, DURATION_S);

  uint32_t ok = 0, bad = 0, dec = 0, norm = 0, tmo = 0, err = 0;
  uint32_t tot_ok = 0, tot_bad = 0;
  uint32_t last = rd_mcycle(), sec = 0;

  while (sec < DURATION_S) {
    for (int g = 0; g < AE_GOLDEN_N; g++) {
      uint32_t r = ae_score_window_checked(raw[g], 0);
      if (r == NN_ERR_DECOUPLED) dec++;
      else if (r == NN_ERR_NO_RM) norm++;
      else if (r == NN_ERR_TIMEOUT) tmo++;
      else if (NN_IS_ERR(r)) err++;
      else if (r == (uint32_t)exp[g]) ok++;
      else bad++;
    }

    uint32_t now = rd_mcycle();
    if (now - last >= CYCLES_PER_S) {
      last += CYCLES_PER_S;
      sec++;
      printf("t=%u id=%08x ok=%u bad=%u decoupled=%u no_rm=%u timeout=%u err=%u\n\r",
             sec, nn_info(NN_INFO_RM_ID), ok, bad, dec, norm, tmo, err);
      tot_ok += ok;
      tot_bad += bad;
      ok = bad = dec = norm = tmo = err = 0;
    }
  }

  printf("done: ok=%u bad=%u\n\r%s\n\r", tot_ok, tot_bad, tot_bad ? "RESULT: FAIL" : "RESULT: PASS");
  return tot_bad ? SIMPLYV_ERROR : SIMPLYV_OK;
}
