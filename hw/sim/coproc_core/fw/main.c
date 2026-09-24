// Description: Core + co-processor integration tests (echo RM). Every test
//              targets a pipeline hazard or a shim guarantee from
//              doc/STAGE2_PLAN.md. Returns the number of failures (0 = pass).

#include <stdint.h>

#include "nn_coproc.h"

#define TB_EXIT     (*(volatile uint32_t *)0x20000000)
#define TB_PUTC     (*(volatile uint32_t *)0x20000004)
#define TB_IRQ_SET  (*(volatile uint32_t *)0x20000010)
#define TB_IRQ_CLR  (*(volatile uint32_t *)0x20000014)
#define TB_DBG_SET  (*(volatile uint32_t *)0x20000018)
#define TB_DECOUPLE (*(volatile uint32_t *)0x2000001C)

// Echo RM ops
#define OP_ECHO  0x3F
#define OP_DELAY 0x3E
#define OP_HANG  0x3D
#define OP_MEMW  0x3C
#define OP_MEMR  0x3B

#define ECHO_RM_ID 0x0EC00001u

extern volatile uint32_t dbg_count;
static volatile uint32_t irq_count;
static volatile uint32_t illegal_count;
static uint32_t fails;

static void puts_(const char *s) { while (*s) TB_PUTC = (uint32_t)*s++; }

static void puthex(uint32_t v) {
  for (int i = 7; i >= 0; i--) TB_PUTC = (uint32_t)"0123456789abcdef"[(v >> (4 * i)) & 0xF];
}

static void check(const char *name, uint32_t got, uint32_t exp) {
  if (got != exp) {
    fails++;
    puts_("FAIL ");
    puts_(name);
    puts_(": got 0x");
    puthex(got);
    puts_(" expected 0x");
    puthex(exp);
    puts_("\n");
  }
}

static inline uint32_t rdcycle(void) {
  uint32_t c;
  __asm__ volatile("csrr %0, mcycle" : "=r"(c));
  return c;
}

uint32_t trap_handler(uint32_t mcause, uint32_t mepc) {
  if (mcause == 0x8000000Bu) {  // machine external interrupt
    TB_IRQ_CLR = 1;
    irq_count++;
    return mepc;
  }
  if (mcause == 2) {  // illegal instruction: skip it (all tested encodings are 32-bit)
    illegal_count++;
    return mepc + 4;
  }
  puts_("unexpected trap, mcause 0x");
  puthex(mcause);
  puts_("\n");
  TB_EXIT = 100;
  return mepc;
}

static uint32_t lfsr = 0xACE1u;
static uint32_t rnd(void) {
  lfsr ^= lfsr << 13;
  lfsr ^= lfsr >> 17;
  lfsr ^= lfsr << 5;
  return lfsr;
}

int main(void) {
  uint32_t r, t0, t1;

  dbg_count = 0;
  irq_count = 0;
  illegal_count = 0;
  fails = 0;
  __asm__ volatile("csrw 0x320, zero");  // mcountinhibit: enable mcycle

  // 1. INFO answered by the shim, then by the RM
  r = nn_info(NN_INFO_SHIM);
  check("shim magic", r >> 16, NN_SHIM_MAGIC);
  check("shim version", (r >> 8) & 0xFF, 1);
  check("shim status (rm present, coupled)", r & 0x3, 0x2);
  check("rm id", nn_info(NN_INFO_RM_ID), ECHO_RM_ID);
  check("unsupported op", NN_OP(0x10, 1, 2), NN_ERR_UNSUPPORTED);

  // 2. Random operands, result used by the very next instruction
  for (int i = 0; i < 200; i++) {
    uint32_t a = rnd(), b = rnd();
    r = NN_OP(OP_ECHO, a, b);
    check("echo", r ^ a, (a + b) ^ a);
  }

  // 3. Chain: each op depends on the previous result
  r = 0;
  for (int i = 0; i < 50; i++) r = NN_OP(OP_ECHO, r, 3);
  check("chain", r, 150);

  // 4. Back-to-back independent ops, then a mix of loads/stores and ops
  {
    volatile uint32_t buf[8];
    for (int i = 0; i < 8; i++) buf[i] = rnd();
    uint32_t s = 0, e = 0;
    for (int i = 0; i < 8; i++) {
      s += NN_OP(OP_ECHO, buf[i], i);
      e += buf[i] + (uint32_t)i;
      buf[i] = NN_OP(OP_ECHO, buf[i], 1);
    }
    check("mixed sum", s, e);
  }

  // 5. jalr through rd, right after a short and after a long op
  {
    uint32_t ok;
    __asm__ volatile(
        "la    t0, 1f\n"
        ".insn r 0x0b, 0, 0x3f, t1, t0, zero\n"
        "jalr  zero, 0(t1)\n"
        "li    %0, 0\n"
        "j     2f\n"
        "1: li %0, 1\n"
        "2:\n"
        : "=r"(ok)
        :
        : "t0", "t1");
    check("jalr after echo", ok, 1);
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

  // 6. Illegal encodings trap and are not dispatched
  __asm__ volatile(".insn r 0x0b, 0, 0x3f, x0, a0, a1");  // rd = x0
  __asm__ volatile(".insn r 0x0b, 1, 0x3f, t0, a0, a1" ::: "t0");  // funct3 != 0
  __asm__ volatile(".insn r 0x0b, 0, 0x7f, t0, a0, a1" ::: "t0");  // funct7[6] = 1
  check("illegal traps", illegal_count, 3);
  check("echo after illegal", NN_OP(OP_ECHO, 40, 2), 42);

  // 7. Long op
  t0 = rdcycle();
  r = NN_OP(OP_DELAY, 0x1234, 2000);
  t1 = rdcycle();
  check("delay result", r, 0x1234);
  check("delay took >= 2000 cycles", (t1 - t0) >= 2000, 1);

  // 8. Interrupt taken while an op is in flight
  __asm__ volatile("csrs mie, %0" ::"r"(1u << 11));
  __asm__ volatile("csrsi mstatus, 8");
  TB_IRQ_SET = 50;
  r = NN_OP(OP_DELAY, 0xABCD, 3000);
  check("delay with irq", r, 0xABCD);
  for (volatile int i = 0; i < 100; i++);
  check("irq count", irq_count, 1);
  __asm__ volatile("csrci mstatus, 8");

  // 9. Debug request while an op is in flight
  TB_DBG_SET = 50;
  r = NN_OP(OP_DELAY, 0x5555, 3000);
  check("delay with debug", r, 0x5555);
  for (volatile int i = 0; i < 100; i++);
  check("debug entries", dbg_count, 1);

  // 10. An RM that never answers: the shim times out and resets the RP
  check("hang -> timeout", NN_OP(OP_HANG, 0, 0), NN_ERR_TIMEOUT);
  check("echo after timeout", NN_OP(OP_ECHO, 1, 2), 3);

  // 11. Decouple: the shim answers, INFO shows it, the RM resumes afterwards
  TB_DECOUPLE = 1;
  for (volatile int i = 0; i < 10; i++);
  check("shim status decoupled", nn_info(NN_INFO_SHIM) & 0x1, 1);
  check("echo decoupled", NN_OP(OP_ECHO, 1, 2), NN_ERR_DECOUPLED);
  TB_DECOUPLE = 0;
  for (volatile int i = 0; i < 10; i++);
  check("echo recoupled", NN_OP(OP_ECHO, 5, 6), 11);

  // 12. Decouple while an op is in flight
  {
    uint32_t res;
    __asm__ volatile(
        "li    t2, 3000\n"
        ".insn r 0x0b, 0, 0x3e, %0, %1, t2\n"
        "sw    %2, 0(%3)\n"  // TB_DECOUPLE = 1 while the op runs
        : "=&r"(res)
        : "r"(0x7777u), "r"(1u), "r"(&TB_DECOUPLE)
        : "t2", "memory");
    check("decouple mid-op", res, NN_ERR_DECOUPLED);
    TB_DECOUPLE = 0;
    for (volatile int i = 0; i < 10; i++);
    check("echo after mid-op decouple", NN_OP(OP_ECHO, 7, 8), 15);
  }

  // 13. RP memory port: write and read back
  for (uint32_t i = 0; i < 64; i++) check("memw", NN_OP(OP_MEMW, i * 37, i * 0x01010101u ^ 0xA5A5A5A5u), 0);
  for (uint32_t i = 0; i < 64; i++) check("memr", NN_OP(OP_MEMR, i * 37, 0), i * 0x01010101u ^ 0xA5A5A5A5u);

  // 14. Cost of one short op, as seen by the core
  t0 = rdcycle();
  for (int i = 0; i < 100; i++) r = NN_OP(OP_ECHO, r, 1);
  t1 = rdcycle();
  puts_("cycles per dependent echo (x100): ");
  puthex(t1 - t0);
  puts_("\n");

  puts_(fails ? "RESULT: FAIL\n" : "RESULT: PASS\n");
  return (int)fails;
}
