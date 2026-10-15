# Description: Verilator test of the sensor DMA (step 17): sdma_top with the
#              sensor emulator against an AXI memory standing in for NNMEM.
#              Each case streams samples through the emulator into the
#              ring(s); sdma_ref.py checks the NNMEM image byte for byte, the
#              window log and the counters.
#
#   make            all cases
#   make case-<c>   one case (see CASES)

SHELL := /bin/bash

ROOT      := $(abspath ../../..)
MGMT      := $(ROOT)/hw/xilinx/rtl/mgmt
SDMA      := $(ROOT)/hw/xilinx/rtl/sdma
BUILD     := build
VERILATOR ?= verilator
PYTHON    ?= python3

SRC := $(MGMT)/mgmt_spi.sv $(MGMT)/mgmt_axi.sv $(SDMA)/sens_emu.sv $(SDMA)/sdma_top.sv \
       ../mgmt/axi_mem.sv tb_sdma.sv
SIM := $(BUILD)/obj/Vtb_sdma

VFLAGS := --binary --timing -j 0 -Wno-fatal -Wno-WIDTH --top-module tb_sdma

# name: n len win hop mirror
CASES := hop104 hop2_wrap hop1_mirror hop104_mirror hop208_wrap
hop104        := 2400 2048 208 104 0
hop2_wrap     := 1000  512 208   2 0
hop1_mirror   := 1000  512 208   1 1
hop104_mirror := 2400 2048 208 104 1
hop208_wrap   := 4000  400 208 208 0

.PHONY: all run lint clean $(addprefix case-,$(CASES))
all: run
run: $(addprefix case-,$(CASES))
	@echo "sdma: all cases PASS"

$(SIM): $(SRC)
	mkdir -p $(BUILD)
	$(VERILATOR) $(VFLAGS) -Mdir $(BUILD)/obj $(SRC) > $(BUILD)/verilator.log 2>&1 \
		|| (tail -40 $(BUILD)/verilator.log; false)

$(BUILD)/samples.hex: sdma_ref.py
	mkdir -p $(BUILD)
	$(PYTHON) sdma_ref.py gen --n 4096 --out $@

$(addprefix case-,$(CASES)): case-%: $(SIM) $(BUILD)/samples.hex
	@set -- $($*); \
	$(SIM) +samples=$(BUILD)/samples.hex +out=$(BUILD)/out_$*.txt \
		+n=$$1 +len=$$2 +win=$$3 +hop=$$4 +mirror=$$5 | tee $(BUILD)/sim_$*.log; \
	grep -q 'RESULT: PASS' $(BUILD)/sim_$*.log && \
	$(PYTHON) sdma_ref.py check --samples $(BUILD)/samples.hex --out $(BUILD)/out_$*.txt \
		--n $$1 --len $$2 --win $$3 --hop $$4 --mirror $$5

lint:
	$(VERILATOR) --lint-only -Wall -Wno-fatal --top-module sdma_top -Wno-DECLFILENAME \
		$(MGMT)/mgmt_spi.sv $(MGMT)/mgmt_axi.sv $(SDMA)/sens_emu.sv $(SDMA)/sdma_top.sv 2>&1 \
		| grep -E '^%(Error|Warning)' | grep -v 'mgmt_' || true

clean:
	rm -rf $(BUILD)
