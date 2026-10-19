# Description: Verilator test of the sensor emulator's MBUS slave (step 19):
#              sens_emu_regs with sens_emu, read by an SPI master model standing
#              in for the AXI Quad SPI (latched DRDY, overrun count, registers).
#
#   make        build and run

SHELL := /bin/bash

ROOT      := $(abspath ../../..)
SDMA      := $(ROOT)/hw/xilinx/rtl/sdma
BUILD     := build
VERILATOR ?= verilator

SRC := $(SDMA)/sens_emu.sv $(SDMA)/sens_emu_regs.sv tb_sens_emu.sv
SIM := $(BUILD)/obj/Vtb_sens_emu

VFLAGS := --binary --timing -j 0 -Wno-fatal -Wno-WIDTH --top-module tb_sens_emu

.PHONY: all run lint clean
all: run

$(SIM): $(SRC)
	mkdir -p $(BUILD)
	$(VERILATOR) $(VFLAGS) -Mdir $(BUILD)/obj $(SRC) > $(BUILD)/verilator.log 2>&1 \
		|| (tail -40 $(BUILD)/verilator.log; false)

run: $(SIM)
	$(SIM) | tee $(BUILD)/sim.log
	grep -q 'RESULT: PASS' $(BUILD)/sim.log

lint:
	$(VERILATOR) --lint-only -Wall -Wno-fatal --top-module sens_emu_regs -Wno-DECLFILENAME \
		$(SDMA)/sens_emu.sv $(SDMA)/sens_emu_regs.sv 2>&1 | grep -E '^%(Error|Warning)' || true

clean:
	rm -rf $(BUILD)
