// Description:
//   Swap monitor for the NN co-processor. Runs inference on the 8 golden
//   feature vectors in a loop for DURATION_S seconds and prints one line per
//   second:
//     t=<s> id=<RM_ID> ok=<n> bad=<n> decoupled=<n> no_rm=<n> timeout=<n> err=<n>
//   ok/bad: results checked against the golden table of the RM that answered
//   (identified by INFO RM_ID + CRC); decoupled/no_rm/timeout: NN_ERR_DECOUPLED /
//   NN_ERR_NO_RM / NN_ERR_TIMEOUT answers; err: any other error or unknown RM.
//   The CPU never waits on the RP for long, so the program keeps running while
//   the host decouples or reconfigures it (make coproc_decouple, program_partial).
//   Start it with `make gdb_start` so that OpenOCD can release the cable.
//
//   With -DNN_LOOP_FEAT (coproc_loop_feat, step 11) each window starts from
//   its raw samples in NNMEM: FCLR; FWIN; FFIN 1; WAIT, and the 21 features
//   (RDO 64+i) must also equal golden.h for the result to count as ok.

#include "simplyv.h"
#include <stdint.h>

#include "../../ae_common/golden.h"
#include "../../ae_common/nn_coproc.h"
#include "../../ae_common/nn_rm_table.h"

#ifndef DURATION_S
#define DURATION_S 300
#endif
#define CYCLES_PER_S (20u * 1000u * 1000u)

static inline uint32_t rd_mcycle(void) {
  uint32_t c;
#ifdef NO_ZICSR
  __asm__ volatile("rdcycle %0" : "=r"(c));  // CORE=picorv32
#else
  __asm__ volatile("csrr %0, mcycle" : "=r"(c));
#endif
  return c;
}

int main(void) {
  simplyv_init();
#ifndef NO_ZICSR
  __asm__ volatile("csrw 0x320, zero");  // mcountinhibit: enable mcycle
#endif

#ifdef NN_LOOP_FEAT
  // Raw windows into NNMEM; NNMEM is static, so they survive every swap
  int16_t (*raw)[AE_WINDOW][3] = (int16_t (*)[AE_WINDOW][3])_peripheral_NNMEM_0_start;
  for (int g = 0; g < AE_GOLDEN_N; g++)
    for (int i = 0; i < AE_WINDOW; i++)
      for (int a = 0; a < 3; a++) raw[g][i][a] = ae_golden_raw[g][i][a];
  const char *mode = "raw windows (FWIN + FFIN)";
#else
  const char *mode = "features (WRF2 + RUN)";
#endif
  printf("\n\r=== NN co-processor swap monitor, %s, %s, %u s ===\n\r", NN_BACKEND_NAME, mode,
         DURATION_S);

  uint32_t ok = 0, bad = 0, dec = 0, norm = 0, tmo = 0, err = 0;
  uint32_t tot_ok = 0, tot_bad = 0;
  uint32_t last = rd_mcycle(), sec = 0, id = 0;

  while (sec < DURATION_S) {
    for (int g = 0; g < AE_GOLDEN_N; g++) {
      id = nn_info(NN_INFO_RM_ID);
      uint32_t crc = nn_info(NN_INFO_CRC);
      const nn_rm_t *rm = nn_rm_lookup(id, crc);
      const int32_t *exp = rm ? rm->score : 0;

      uint32_t r = 0;
#ifdef NN_LOOP_FEAT
      r = NN_OP(NN_OP_FCLR, 0, 0);
      if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_FWIN, (uintptr_t)raw[g], AE_WINDOW);
      if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_FFIN, 1, 0);
      if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_WAIT, 0, 0);
      uint32_t fbad = 0;
      for (int i = 0; i < AE_N_FEAT && !NN_IS_ERR(r); i++) {
        // a feature is sign-extended (upper half 0 or 0xFFFF), an error 0x8000_00xx
        uint32_t f = NN_OP(NN_OP_RDO, NN_RDO_FEAT + i, 0);
        if ((f >> 16) == 0x8000u) r = f;
        else if ((int16_t)f != ae_golden_feat[g][i]) fbad = 1;
      }
#else
      const uint32_t fbad = 0;
      for (int k = 0; k < 11 && !NN_IS_ERR(r); k++) {
        uint32_t lo = (uint16_t)ae_golden_feat[g][2 * k];
        uint32_t hi = (2 * k + 1 < AE_N_FEAT) ? (uint16_t)ae_golden_feat[g][2 * k + 1] : 0;
        r = NN_OP(NN_OP_WRF2, k, lo | (hi << 16));
      }
      if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_RUN, 0, 0);
      if (!NN_IS_ERR(r)) r = NN_OP(NN_OP_WAIT, 0, 0);
#endif

      if (r == NN_ERR_DECOUPLED) dec++;
      else if (r == NN_ERR_NO_RM) norm++;
      else if (r == NN_ERR_TIMEOUT) tmo++;
      else if (NN_IS_ERR(r) || exp == 0) err++;
      else if (r == (uint32_t)exp[g] && !fbad) ok++;
      else bad++;
    }

    uint32_t now = rd_mcycle();
    if (now - last >= CYCLES_PER_S) {
      last += CYCLES_PER_S;
      sec++;
      printf("t=%u id=%08x ok=%u bad=%u decoupled=%u no_rm=%u timeout=%u err=%u\n\r",
             sec, id, ok, bad, dec, norm, tmo, err);
      tot_ok += ok;
      tot_bad += bad;
      ok = bad = dec = norm = tmo = err = 0;
    }
  }

  printf("done: ok=%u bad=%u\n\r%s\n\r", tot_ok, tot_bad, tot_bad ? "RESULT: FAIL" : "RESULT: PASS");
  return tot_bad ? SIMPLYV_ERROR : SIMPLYV_OK;
}
