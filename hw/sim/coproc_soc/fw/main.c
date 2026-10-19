// Description: Firmware of the multi-core testbench (step 18): the loaded RM
//              (found by INFO RM_ID + CRC in nn_rm_table.h) through every path a
//              program uses, against its golden results for the 8 golden windows:
//                1. WRF2 x 11, RUN 0 -> NNMEM, WAIT        features from the CPU
//                2. RUN NNMEM -> NNMEM, WAIT               features from NNMEM
//                3. FCLR, FWIN window, FFIN 1 -> NNMEM, WAIT
//                                                          raw window from NNMEM
//              Each checks the score (WAIT, NNMEM word 11, RDO 63) and the
//              reconstruction (NNMEM words 0-10, RDO 0-20); path 3 also the
//              features (RDO 64-84). Through the APU (custom-0) or, with
//              NN_BACKEND_AXI, NNCTL. Returns the number of failures (0 = pass).

#include <stdint.h>

#include "nn_coproc.h"
#include "nn_rm_table.h"
#include "golden.h"

#define TB_PUTC   (*(volatile uint32_t *)0x20000004)
#define TB_CYCLES (*(volatile uint32_t *)0x20000020)

// NNMEM (bus addresses): raw window, feature words, result words
#define NNMEM_BASE 0x00050000u
#define NNMEM_RAW  ((volatile int16_t *)(NNMEM_BASE + 0x0000))
#define NNMEM_FEAT ((volatile uint32_t *)(NNMEM_BASE + 0x1000))
#define NNMEM_RES  ((volatile uint32_t *)(NNMEM_BASE + 0x1100))

static uint32_t fails;

// Cycle counter after r is known: the APU result may arrive after later loads,
// so first make the core wait for it (a branch on r)
static inline uint32_t cycles_after(uint32_t r) {
  if (r == 0x5A5A5A5Au) TB_PUTC = '?';
  return TB_CYCLES;
}

static void puts_(const char *s) { while (*s) TB_PUTC = (uint32_t)*s++; }

static void puthex(uint32_t v) {
  for (int i = 7; i >= 0; i--) TB_PUTC = (uint32_t)"0123456789abcdef"[(v >> (4 * i)) & 0xF];
}

static void putdec(uint32_t v) {
  char b[11];
  int n = 0;
  do { b[n++] = (char)('0' + v % 10); v /= 10; } while (v);
  while (n) TB_PUTC = (uint32_t)b[--n];
}

static void check(const char *what, int g, uint32_t got, uint32_t exp) {
  if (got == exp) return;
  if (++fails <= 10) {
    puts_("FAIL ");
    puts_(what);
    puts_(" window ");
    putdec((uint32_t)g);
    puts_(": got ");
    puthex(got);
    puts_(" expected ");
    puthex(exp);
    puts_("\n");
  }
}

// Results of window g in NNMEM_RES and the RM's registers
static void check_results(const char *what, int g, const nn_rm_t *rm, uint32_t wait) {
  check(what, g, wait, (uint32_t)rm->score[g]);
  check(what, g, NNMEM_RES[11], (uint32_t)rm->score[g]);
  check(what, g, NN_OP(NN_OP_RDO, NN_RDO_SCORE, 0), (uint32_t)rm->score[g]);
  for (int k = 0; k < 11; k++) {
    uint32_t exp = (uint16_t)rm->recon[g][2 * k];
    if (2 * k + 1 < AE_N_FEAT) exp |= (uint32_t)(uint16_t)rm->recon[g][2 * k + 1] << 16;
    check(what, g, NNMEM_RES[k], exp);
  }
  for (int i = 0; i < AE_N_FEAT; i++)
    check(what, g, NN_OP(NN_OP_RDO, i, 0), (uint32_t)(int32_t)rm->recon[g][i]);
}

static uint32_t pack(const int16_t *f, int k) {
  uint32_t w = (uint16_t)f[2 * k];
  if (2 * k + 1 < AE_N_FEAT) w |= (uint32_t)(uint16_t)f[2 * k + 1] << 16;
  return w;
}

int main(void) {
  puts_("coproc_soc: " NN_BACKEND_NAME "\n");
  uint32_t shim = nn_info(NN_INFO_SHIM);
  if ((shim >> 16) != NN_SHIM_MAGIC) {
    puts_("FAIL shim INFO ");
    puthex(shim);
    puts_("\n");
    return 1;
  }
  uint32_t id = nn_info(NN_INFO_RM_ID), crc = nn_info(NN_INFO_CRC);
  const nn_rm_t *rm = nn_rm_lookup(id, crc);
  puts_("RM_ID ");
  puthex(id);
  puts_(" CRC ");
  puthex(crc);
  if (!rm) {
    puts_(": unknown RM\n");
    return 1;
  }
  puts_(": RM ");
  TB_PUTC = (uint32_t)rm->name;
  puts_("\n");

  uint32_t c_run = 0, c_win = 0;
  for (int g = 0; g < AE_GOLDEN_N; g++) {
    const int16_t *feat = ae_golden_feat[g];

    // 1. features from the CPU
    for (int k = 0; k < 11; k++) check("WRF2", g, NN_OP(NN_OP_WRF2, k, pack(feat, k)), 0);
    for (int k = 0; k < 12; k++) NNMEM_RES[k] = 0xDEADBEEF;
    uint32_t t0 = TB_CYCLES;
    check("RUN", g, NN_OP(NN_OP_RUN, 0, (uintptr_t)NNMEM_RES), 0);
    uint32_t s = NN_OP(NN_OP_WAIT, 0, 0);
    c_run = cycles_after(s) - t0;
    check_results("WRF2+RUN", g, rm, s);

    // 2. features from NNMEM
    for (int k = 0; k < 11; k++) NNMEM_FEAT[k] = pack(feat, k);
    for (int k = 0; k < 12; k++) NNMEM_RES[k] = 0xDEADBEEF;
    check("RUN", g, NN_OP(NN_OP_RUN, (uintptr_t)NNMEM_FEAT, (uintptr_t)NNMEM_RES), 0);
    check_results("RUN nnmem", g, rm, NN_OP(NN_OP_WAIT, 0, 0));

    // 3. raw window from NNMEM through the feature unit
    for (int i = 0; i < AE_WINDOW; i++)
      for (int a = 0; a < 3; a++) NNMEM_RAW[3 * i + a] = ae_golden_raw[g][i][a];
    for (int k = 0; k < 12; k++) NNMEM_RES[k] = 0xDEADBEEF;
    t0 = TB_CYCLES;
    check("FCLR", g, NN_OP(NN_OP_FCLR, 0, 0), 0);
    check("FWIN", g, NN_OP(NN_OP_FWIN, (uintptr_t)NNMEM_RAW, AE_WINDOW), AE_WINDOW);
    check("FFIN", g, NN_OP(NN_OP_FFIN, 1, (uintptr_t)NNMEM_RES), 0);
    s = NN_OP(NN_OP_WAIT, 0, 0);
    c_win = cycles_after(s) - t0;
    check_results("FWIN+FFIN", g, rm, s);
    for (int i = 0; i < AE_N_FEAT; i++)
      check("features", g, NN_OP(NN_OP_RDO, NN_RDO_FEAT + i, 0), (uint32_t)(int32_t)feat[i]);
  }

  puts_("cycles, window 7: RUN to WAIT ");
  putdec(c_run);
  puts_(", FCLR to WAIT ");
  putdec(c_win);
  puts_("\n");
  puts_(fails ? "RESULT: FAIL\n" : "RESULT: PASS\n");
  return (int)fails;
}
