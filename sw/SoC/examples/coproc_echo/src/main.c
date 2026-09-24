// Description: Board smoke test of the co-processor path with the echo RM
//              (the board counterpart of hw/sim/coproc_core): shim and RM INFO,
//              random and dependent ops, jalr through rd, a long op, an RM that
//              never answers, and the cost of one op. Prints RESULT: PASS/FAIL.

#include "simplyv.h"
#include <stdint.h>

#include "../../ae_common/nn_coproc.h"

#define OP_ECHO  0x3F
#define OP_DELAY 0x3E
#define OP_HANG  0x3D

#define ECHO_RM_ID 0x0EC00001u

static uint32_t fails;

static inline uint32_t rd_mcycle(void) {
  uint32_t c;
  __asm__ volatile("csrr %0, mcycle" : "=r"(c));
  return c;
}

static void check(const char *name, uint32_t got, uint32_t exp) {
  if (got != exp) {
    fails++;
    printf("FAIL %s: got 0x%08x expected 0x%08x\n\r", name, got, exp);
  }
}

int main() {
  uint32_t r, t0, t1, lfsr = 0xACE1u;

  simplyv_init();
  fails = 0;
  __asm__ volatile("csrw 0x320, zero");  // mcountinhibit: enable mcycle

  printf("\n\r=== NN co-processor path, echo RM ===\n\r");

  r = nn_info(NN_INFO_SHIM);
  printf("shim INFO 0x%08x, RM_ID 0x%08x\n\r", r, nn_info(NN_INFO_RM_ID));
  check("shim magic", r >> 16, NN_SHIM_MAGIC);
  check("shim status (rm present, coupled)", r & 0x3, 0x2);
  check("rm id", nn_info(NN_INFO_RM_ID), ECHO_RM_ID);
  check("unsupported op", NN_OP(0x10, 1, 2), NN_ERR_UNSUPPORTED);

  for (int i = 0; i < 1000; i++) {
    uint32_t a, b;
    lfsr ^= lfsr << 13; lfsr ^= lfsr >> 17; lfsr ^= lfsr << 5; a = lfsr;
    lfsr ^= lfsr << 13; lfsr ^= lfsr >> 17; lfsr ^= lfsr << 5; b = lfsr;
    check("echo", NN_OP(OP_ECHO, a, b), a + b);
  }

  r = 0;
  for (int i = 0; i < 50; i++) r = NN_OP(OP_ECHO, r, 3);
  check("chain", r, 150);

  {
    uint32_t ok;
    __asm__ volatile(
        "la    t0, 1f\n"
        "li    t2, 300\n"
        ".insn r 0x0b, 0, 0x3e, t1, t0, t2\n"
        "jalr  zero, 0(t1)\n"
        "li    %0, 0\n"
        "j     2f\n"
        "1: li %0, 1\n"
        "2:\n"
        : "=r"(ok)
        :
        : "t0", "t1", "t2");
    check("jalr after delay", ok, 1);
  }

  t0 = rd_mcycle();
  r = NN_OP(OP_DELAY, 0x1234, 2000);
  t1 = rd_mcycle();
  check("delay result", r, 0x1234);
  printf("DELAY 2000: %u cycles\n\r", t1 - t0);

  t0 = rd_mcycle();
  r = NN_OP(OP_HANG, 0, 0);
  t1 = rd_mcycle();
  check("hang -> timeout", r, NN_ERR_TIMEOUT);
  printf("HANG: 0x%08x after %u cycles\n\r", r, t1 - t0);
  check("echo after timeout", NN_OP(OP_ECHO, 1, 2), 3);

  r = 0;
  t0 = rd_mcycle();
  for (int i = 0; i < 100; i++) r = NN_OP(OP_ECHO, r, 1);
  t1 = rd_mcycle();
  check("100 dependent echoes", r, 100);
  printf("dependent ECHO: %u cycles per op (x100: %u)\n\r", (t1 - t0) / 100, t1 - t0);

  printf(fails ? "RESULT: FAIL (%u)\n\r" : "RESULT: PASS\n\r", fails);
  return fails ? SIMPLYV_ERROR : SIMPLYV_OK;
}
