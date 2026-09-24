// Description:
//   Swap monitor for the NN co-processor. Runs inference on the 8 golden
//   feature vectors in a loop for DURATION_S seconds and prints one line per
//   second:
//     t=<s> id=<RM_ID> ok=<n> bad=<n> dec=<n> norm=<n> tmo=<n> err=<n>
//   ok/bad: results checked against the golden table of the RM that answered
//   (identified by INFO RM_ID + CRC); dec/norm/tmo: NN_ERR_DECOUPLED /
//   NN_ERR_NO_RM / NN_ERR_TIMEOUT answers; err: any other error or unknown RM.
//   The CPU never waits on the RP for long, so the program keeps running while
//   the host decouples or reconfigures it (make coproc_decouple, program_partial).
//   Start it with `make gdb_start` so that OpenOCD can release the cable.

#include "simplyv.h"
#include <stdint.h>

#include "../../ae_common/golden.h"
#include "../../ae_common/golden_rm_a.h"
#include "../../ae_common/golden_rm_b.h"
#include "../../ae_common/nn_coproc.h"

#ifndef DURATION_S
#define DURATION_S 120
#endif
#define CYCLES_PER_S (20u * 1000u * 1000u)

static inline uint32_t rd_mcycle(void) {
  uint32_t c;
  __asm__ volatile("csrr %0, mcycle" : "=r"(c));
  return c;
}

int main(void) {
  simplyv_init();
  __asm__ volatile("csrw 0x320, zero");  // mcountinhibit: enable mcycle

  printf("\n\r=== NN co-processor swap monitor, %u s ===\n\r", DURATION_S);

  uint32_t ok = 0, bad = 0, dec = 0, norm = 0, tmo = 0, err = 0;
  uint32_t tot_ok = 0, tot_bad = 0;
  uint32_t last = rd_mcycle(), sec = 0, id = 0;

  while (sec < DURATION_S) {
    for (int g = 0; g < AE_GOLDEN_N; g++) {
      id = nn_info(NN_INFO_RM_ID);
      uint32_t crc = nn_info(NN_INFO_CRC);
      const int32_t *exp = 0;
      if (id == RM_A_ID && crc == RM_A_CRC) exp = rm_a_golden_score;
      else if (id == RM_B_ID && crc == RM_B_CRC) exp = rm_b_golden_score;

      uint32_t r = 0;
      for (int k = 0; k < 11 && !NN_IS_ERR(r); k++) {
        uint32_t lo = (uint16_t)ae_golden_feat[g][2 * k];
        uint32_t hi = (2 * k + 1 < AE_N_FEAT) ? (uint16_t)ae_golden_feat[g][2 * k + 1] : 0;
        r = NN_OP(NN_OP_WRF2, k, lo | (hi << 16));
      }
      if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_RUN, 0, 0);
      if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_WAIT, 0, 0);

      if (r == NN_ERR_DECOUPLED) dec++;
      else if (r == NN_ERR_NO_RM) norm++;
      else if (r == NN_ERR_TIMEOUT) tmo++;
      else if (NN_IS_ERR(r) || exp == 0) err++;
      else if (r == (uint32_t)exp[g]) ok++;
      else bad++;
    }

    uint32_t now = rd_mcycle();
    if (now - last >= CYCLES_PER_S) {
      last += CYCLES_PER_S;
      sec++;
      printf("t=%u id=%08x ok=%u bad=%u dec=%u norm=%u tmo=%u err=%u\n\r",
             sec, id, ok, bad, dec, norm, tmo, err);
      tot_ok += ok;
      tot_bad += bad;
      ok = bad = dec = norm = tmo = err = 0;
    }
  }

  printf("done: ok=%u bad=%u\n\r%s\n\r", tot_ok, tot_bad, tot_bad ? "RESULT: FAIL" : "RESULT: PASS");
  return tot_bad ? SIMPLYV_ERROR : SIMPLYV_OK;
}
