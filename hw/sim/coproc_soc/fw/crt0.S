// Startup of the multi-core testbench firmware: no CSRs (PicoRV32 traps on
// them). CV32E40P and PicoRV32 start at 0x0, Ibex at boot address + 0x80.

    .section .text.init
    .option norvc
    .globl _boot
_boot:
    j     _start
    .org  0x80
    j     _start

    .globl _start
_start:
    la    sp, _stack_top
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
