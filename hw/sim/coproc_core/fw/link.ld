/* 64 KiB RAM: program 0x0-0xEFFF, debug stub 0xF000, debug exception 0xF100, debug data 0xF800 */
OUTPUT_ARCH(riscv)
ENTRY(_start)

MEMORY
{
  RAM (rwx) : ORIGIN = 0x00000000, LENGTH = 0xF000
  DBG (rwx) : ORIGIN = 0x0000F000, LENGTH = 0x1000
}

SECTIONS
{
  .text : { *(.text.init) *(.text .text.*) } > RAM
  .rodata : { *(.rodata .rodata.* .srodata .srodata.*) } > RAM
  .data : { *(.data .data.* .sdata .sdata.*) } > RAM
  .bss (NOLOAD) : {
    . = ALIGN(4); _bss_start = .;
    *(.bss .bss.* .sbss .sbss.* COMMON)
    . = ALIGN(4); _bss_end = .;
  } > RAM
  _stack_top = ORIGIN(RAM) + LENGTH(RAM);

  .debug_stub 0x0000F000 : { *(.debug_stub) } > DBG
  .debug_except 0x0000F100 : { *(.debug_except) } > DBG
  .debug_data 0x0000F800 : { *(.debug_data) } > DBG
}
