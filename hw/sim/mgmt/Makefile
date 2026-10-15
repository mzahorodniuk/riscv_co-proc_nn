# Description: Verilator test of the management controller (step 16): the
#              SIM build of sw/mgmt on mgmt_top, against a W5500 model, an AXI
#              memory and an ICAPE2 model.
#
#   make             build the firmware and the model, run (SPI div 3)
#   make SPI=10000   the same after switching to div 0, samp 1 (25 MHz SCLK)

SHELL := /bin/bash

ROOT      := $(abspath ../../..)
MGMT      := $(ROOT)/hw/xilinx/rtl/mgmt
FW        := $(ROOT)/sw/mgmt
PICORV32  := $(ROOT)/hw/units/custom_picorv32/rtl/picorv32.v
BUILD     := build
VERILATOR ?= verilator

FW_HEX := $(FW)/build/mgmt_fw_sim.hex
SRC := $(PICORV32) $(MGMT)/mgmt_spi.sv $(MGMT)/mgmt_uart.sv $(MGMT)/mgmt_axi.sv \
       $(MGMT)/mgmt_top.sv ICAPE2.sv axi_mem.sv w5500_model.sv tb_mgmt.sv
SIM := $(BUILD)/obj/Vtb_mgmt

VFLAGS := --binary --timing -j 0 -Wno-fatal -Wno-WIDTH -Wno-MULTIDRIVEN --top-module tb_mgmt \
          -DFW_HEX=\"$(FW_HEX)\"

.PHONY: all run fw lint clean
all: run

fw:
	$(MAKE) -C $(FW) sim

$(SIM): $(SRC)
	mkdir -p $(BUILD)
	$(VERILATOR) $(VFLAGS) -Mdir $(BUILD)/obj $(SRC) > $(BUILD)/verilator.log 2>&1 \
		|| (tail -40 $(BUILD)/verilator.log; false)

SPI ?= 
run: fw $(SIM)
	$(SIM) $(if $(SPI),+spi=$(SPI))

lint:
	$(VERILATOR) --lint-only -Wall -Wno-fatal --top-module mgmt_top -Wno-DECLFILENAME \
		$(PICORV32) $(MGMT)/mgmt_spi.sv $(MGMT)/mgmt_uart.sv $(MGMT)/mgmt_axi.sv $(MGMT)/mgmt_top.sv ICAPE2.sv 2>&1 \
		| grep -E '^%(Error|Warning)' | grep -v picorv32.v || true

clean:
	rm -rf $(BUILD)
