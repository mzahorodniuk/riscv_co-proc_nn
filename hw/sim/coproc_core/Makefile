# Description: Verilator integration test of CV32E40P (COPROC = 1) with the NN
#              co-processor shim and one Reconfigurable Module.
#
#   make            build and run (NN_RM=echo, no stalls)
#   make run STALL=30  random grant stalls on both memory ports (percent)
#   make run AXI=20    background NNCTL (AXI) traffic sharing the shim (percent)
#   make lint       lint the patched core and the co-processor RTL
#
# The core is taken from the pristine upstream clone that fetch_sources.sh leaves
# in hw/units/custom_cv32e40p/cv32e40p and patched here, so this does not depend
# on whether hw/units/custom_cv32e40p/rtl is already patched.

SHELL := /bin/bash

ROOT      := $(abspath ../../..)
UNIT      := $(ROOT)/hw/units/custom_cv32e40p
COPROC    := $(ROOT)/hw/xilinx/rtl/coproc
AE_COMMON := $(ROOT)/sw/SoC/examples/ae_common
BUILD     := build

NN_RM     ?= echo
STALL     ?= 0
AXI       ?= 0
VERILATOR ?= verilator
RV_PREFIX ?= riscv32-unknown-elf-

CORE_INC  := $(UNIT)/cv32e40p/rtl/vendor/pulp_platform_common_cells/include
PATCH     := $(UNIT)/assets/simplyv_coproc_apu.patch

COPROC_SRC := $(COPROC)/nn_coproc_pkg.sv $(COPROC)/rm_$(NN_RM)/nn_rp.sv $(COPROC)/nn_coproc_top.sv \
              $(COPROC)/nn_coproc_axi.sv $(COPROC)/nn_coproc_arb.sv
TB_SRC     := tb_top.sv

FW_SRC := fw/crt0.S fw/main.c
FW_ELF := $(BUILD)/fw.elf
FW_HEX := $(BUILD)/fw.hex

SIM := $(BUILD)/obj_$(NN_RM)/Vtb_top

.PHONY: all run lint clean
all: run

# Patched core sources, in rtl.flist order (the simulation-only files are dropped,
# except the clock-gate model)
$(BUILD)/core.flist: $(UNIT)/rtl.flist $(PATCH)
	rm -rf $(BUILD)/rtl && mkdir -p $(BUILD)/rtl
	for f in $$(grep '^/' $(UNIT)/rtl.flist | grep -v 'tb_wrapper\|tracer'); do cp $$f $(BUILD)/rtl/; done
	patch -p1 --batch --forward -d $(BUILD)/rtl < $(PATCH)
	for f in $$(grep '^/' $(UNIT)/rtl.flist | grep -v 'tb_wrapper\|tracer'); do \
		echo $(abspath $(BUILD))/rtl/$$(basename $$f); done > $@

$(FW_ELF): $(FW_SRC) fw/link.ld $(AE_COMMON)/nn_coproc.h
	mkdir -p $(BUILD)
	$(RV_PREFIX)gcc -march=rv32imc_zicsr -mabi=ilp32 -O2 -nostartfiles -static -I$(AE_COMMON) \
		-T fw/link.ld -o $@ $(FW_SRC)
	$(RV_PREFIX)objdump -d $@ > $(BUILD)/fw.dump

$(FW_HEX): $(FW_ELF)
	$(RV_PREFIX)objcopy -O verilog $< $@

VFLAGS := --binary --timing -j 0 -Wno-fatal -Wno-WIDTH -Wno-CASEINCOMPLETE -Wno-UNOPTFLAT \
          -Wno-COMBDLY -Wno-ASCRANGE -Wno-UNSIGNED -Wno-MULTIDRIVEN -Wno-LATCH \
          --top-module tb_top +incdir+$(CORE_INC) +incdir+$(BUILD)/rtl

$(SIM): $(BUILD)/core.flist $(COPROC_SRC) $(TB_SRC)
	$(VERILATOR) $(VFLAGS) -Mdir $(BUILD)/obj_$(NN_RM) -f $(BUILD)/core.flist $(COPROC_SRC) $(TB_SRC) \
		> $(BUILD)/verilator_$(NN_RM).log 2>&1 || (tail -40 $(BUILD)/verilator_$(NN_RM).log; false)

run: $(SIM) $(FW_HEX)
	$(SIM) +firmware=$(FW_HEX) +stall=$(STALL) +axi=$(AXI)

lint: $(BUILD)/core.flist
	$(VERILATOR) --lint-only -Wall -Wno-fatal --top-module nn_coproc_top $(filter-out %axi.sv %arb.sv,$(COPROC_SRC)) 2>&1 | grep -E '^%(Error|Warning)' || true

clean:
	rm -rf $(BUILD)
