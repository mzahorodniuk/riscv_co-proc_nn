// Startup, trap entry and debug-mode stub for the co-processor testbench.

    .section .text.init
    .globl _start
_start:
    la    sp, _stack_top
    la    t0, trap_entry
    csrw  mtvec, t0
    // Zero .bss
    la    t0, _bss_start
    la    t1, _bss_end
1:  bgeu  t0, t1, 2f
    sw    zero, 0(t0)
    addi  t0, t0, 4
    j     1b
2:  call  main
    li    t0, 0x20000000        // EXIT: a0 = 0 is a pass
    sw    a0, 0(t0)
3:  j     3b

    // Direct-mode trap entry: saves the caller-saved registers, calls
    // uint32_t trap_handler(uint32_t mcause, uint32_t mepc), returns to the mepc
    // it gives back. CV32E40P keeps only mtvec[31:8], so this must be 256-byte aligned.
    .align 8
trap_entry:
    addi  sp, sp, -64
    sw    ra,  0(sp)
    sw    t0,  4(sp)
    sw    t1,  8(sp)
    sw    t2, 12(sp)
    sw    a0, 16(sp)
    sw    a1, 20(sp)
    sw    a2, 24(sp)
    sw    a3, 28(sp)
    sw    a4, 32(sp)
    sw    a5, 36(sp)
    sw    a6, 40(sp)
    sw    a7, 44(sp)
    sw    t3, 48(sp)
    sw    t4, 52(sp)
    sw    t5, 56(sp)
    sw    t6, 60(sp)
    csrr  a0, mcause
    csrr  a1, mepc
    call  trap_handler
    csrw  mepc, a0
    lw    ra,  0(sp)
    lw    t0,  4(sp)
    lw    t1,  8(sp)
    lw    t2, 12(sp)
    lw    a0, 16(sp)
    lw    a1, 20(sp)
    lw    a2, 24(sp)
    lw    a3, 28(sp)
    lw    a4, 32(sp)
    lw    a5, 36(sp)
    lw    a6, 40(sp)
    lw    a7, 44(sp)
    lw    t3, 48(sp)
    lw    t4, 52(sp)
    lw    t5, 56(sp)
    lw    t6, 60(sp)
    addi  sp, sp, 64
    mret

    // Debug mode (dm_halt_addr = 0xF000): count the entry and resume.
    .section .debug_stub, "ax"
    .globl dbg_entry
dbg_entry:
    csrw  0x7b2, t0             // dscratch0
    csrw  0x7b3, t1             // dscratch1
    la    t0, dbg_count
    lw    t1, 0(t0)
    addi  t1, t1, 1
    sw    t1, 0(t0)
    csrr  t1, 0x7b3
    csrr  t0, 0x7b2
    dret

    // Exception in debug mode (dm_exception_addr = 0xF100): fail.
    .section .debug_except, "ax"
dbg_except:
    li    t0, 0x20000000
    li    t1, 99
    sw    t1, 0(t0)
4:  j     4b

    .section .debug_data, "aw"
    .globl dbg_count
dbg_count:
    .word 0
