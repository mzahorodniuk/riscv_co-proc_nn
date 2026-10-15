# Description: Firmware of the management controller (step 16).
#
#   make            build/mgmt_fw.hex          (SoC: UART tap on the SoC's UART)
#   make console    build/mgmt_fw_console.hex  (bring-up: log on the USB-UART)
#   make sim        build/mgmt_fw_sim.hex      (hw/sim/mgmt: fast socket checks)
#
# The hex files are $readmemh images of the controller's RAM, one 32-bit word
# per line, read by hw/xilinx/rtl/mgmt/mgmt_top.sv at synthesis; mgmt_fw.mem
# is mgmt_fw.hex under the name the SoC build uses.

PREFIX  ?= /opt/riscv32/bin/riscv32-unknown-elf-
CC      := $(PREFIX)gcc
OBJCOPY := $(PREFIX)objcopy
SIZE    := $(PREFIX)size
BUILD   := build

CFLAGS  := -march=rv32i -mabi=ilp32 -Os -ffreestanding -nostdlib -Wall -Wextra \
           -ffunction-sections -fdata-sections -fno-builtin
LDFLAGS := -T link.ld -Wl,--gc-sections -Wl,--no-warn-rwx-segments -nostartfiles -lgcc
SRC     := start.S main.c w5500.c
DEPS    := $(SRC) mgmt.h w5500.h link.ld Makefile

.PHONY: all console sim clean
all: $(BUILD)/mgmt_fw.hex $(BUILD)/mgmt_fw.mem
console: $(BUILD)/mgmt_fw_console.hex
sim: $(BUILD)/mgmt_fw_sim.hex

$(BUILD)/mgmt_fw.elf: $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -o $@ $(SRC) $(LDFLAGS)
	$(SIZE) $@

$(BUILD)/mgmt_fw_console.elf: $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DCONSOLE -o $@ $(SRC) $(LDFLAGS)
	$(SIZE) $@

$(BUILD)/mgmt_fw_sim.elf: $(DEPS)
	mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -DSIM -o $@ $(SRC) $(LDFLAGS)
	$(SIZE) $@

$(BUILD)/%.hex: $(BUILD)/%.elf
	$(OBJCOPY) -O binary $< $(BUILD)/$*.bin
	od -An -tx4 -v -w4 $(BUILD)/$*.bin | tr -d ' ' > $@

# The same image for the SoC build: Vivado finds a .mem file added to the
# project by name (hw/xilinx/synth/tcl/add_xilinx_sources.tcl)
$(BUILD)/mgmt_fw.mem: $(BUILD)/mgmt_fw.hex
	cp $< $@

clean:
	rm -rf $(BUILD)
