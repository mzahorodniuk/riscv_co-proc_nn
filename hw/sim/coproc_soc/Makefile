# Description: Verilator multi-core test (step 18): a RISC-V core of the SoC runs
#              fw/main.c against NNCTL, NNMEM and one network RM behind the shim
#              (tb_soc.sv).
#
#   make CORE=cv32e40p NN_RM=q              APU (custom-0) path, CV32E40P only
#   make CORE=cv32e40p NN_RM=q PATH_SEL=axi NNCTL path
#   make CORE=ibex     NN_RM=f              NNCTL (the only path of Ibex/PicoRV32)
#   make CORE=picorv32 NN_RM=h STALL=30     random grant stalls (percent)
#   make all-cores                          every core and path x RMs h q f,
#                                           with and without stalls
#
# CORE   cv32e40p | ibex | picorv32 (default cv32e40p)
# NN_RM  h q f (hw/sim/rm_files.mk; default q)
# The CV32E40P is an APU-patched copy of the pristine upstream clone that
# fetch_sources.sh leaves in hw/units/custom_cv32e40p/cv32e40p (build/core/),
# so this does not depend on whether hw/units/custom_cv32e40p/rtl is patched.

SHELL := /bin/bash

ROOT      := $(abspath ../../..)
COPROC    := $(ROOT)/hw/xilinx/rtl/coproc
UNITS     := $(ROOT)/hw/units
AE_COMMON := $(ROOT)/sw/SoC/examples/ae_common
BUILD     := build

CORE      ?= cv32e40p
NN_RM     ?= q
STALL     ?= 0
VERILATOR ?= verilator
RV_PREFIX ?= riscv32-unknown-elf-

ifeq ($(CORE),cv32e40p)
PATH_SEL  ?= apu
else
PATH_SEL  ?= axi
endif

include $(ROOT)/hw/sim/rm_files.mk

# Core sources, defines and firmware ISA
ifeq ($(CORE),cv32e40p)
CORE_FLIST := $(BUILD)/core/core.flist
CORE_SRC   := -f $(CORE_FLIST)
CORE_DEP   := $(CORE_FLIST)
CORE_INC   := +incdir+$(UNITS)/custom_cv32e40p/cv32e40p/rtl/vendor/pulp_platform_common_cells/include \
              +incdir+$(abspath $(BUILD))/core/rtl
CORE_DEF   := +define+CORE_CV32E40P
MARCH      := rv32imc_zicsr
else ifeq ($(CORE),ibex)
# Vivado's flist order, but packages first (Verilator needs them declared before use)
IBEX_RTL   := $(addprefix $(UNITS)/custom_ibex/rtl/,$(filter-out %.svh %.vh,$(shell cat $(UNITS)/custom_ibex/assets/flist)))
CORE_FILES := $(filter %prim_secded_pkg.sv %prim_util_pkg.sv %prim_mubi_pkg.sv %prim_cipher_pkg.sv %prim_count_pkg.sv %prim_pkg.sv %prim_ram_1p_pkg.sv,$(IBEX_RTL)) \
              $(filter %ibex_pkg.sv,$(IBEX_RTL)) $(filter-out %_pkg.sv,$(IBEX_RTL)) \
              $(UNITS)/custom_ibex/custom_top_wrapper.sv
CORE_SRC   := $(CORE_FILES)
CORE_DEP   := $(CORE_FILES)
CORE_INC   := +incdir+$(UNITS)/custom_ibex/rtl +incdir+$(ROOT)/hw/xilinx/rtl/headers
CORE_DEF   := +define+CORE_IBEX
MARCH      := rv32imc_zicsr
else ifeq ($(CORE),picorv32)
CORE_FILES := $(UNITS)/custom_picorv32/rtl/picorv32.v $(UNITS)/custom_picorv32/custom_top_wrapper.sv
CORE_SRC   := $(CORE_FILES)
CORE_DEP   := $(CORE_FILES)
CORE_INC   := +incdir+$(ROOT)/hw/xilinx/rtl/headers
CORE_DEF   := +define+CORE_PICORV32
MARCH      := rv32im_zicsr
else
$(error CORE must be cv32e40p, ibex or picorv32)
endif

ifeq ($(PATH_SEL),axi)
FW_DEF := -DNN_BACKEND_AXI
else ifeq ($(CORE)$(PATH_SEL),cv32e40papu)
FW_DEF :=
else
$(error PATH_SEL=apu needs CORE=cv32e40p)
endif

TAG     := $(CORE)_$(PATH_SEL)
SRC     := $(COPROC)/nn_coproc_pkg.sv $(RM_SRC) $(COPROC)/nn_coproc_top.sv \
           $(COPROC)/nn_coproc_axi.sv $(COPROC)/nn_coproc_arb.sv tb_soc.sv
SIM     := $(BUILD)/obj_$(CORE)_$(NN_RM)/Vtb_soc
FW_ELF  := $(BUILD)/fw_$(TAG).elf
FW_HEX  := $(BUILD)/fw_$(TAG).hex
RUN_DIR := $(BUILD)/run_$(CORE)_$(NN_RM)

VFLAGS := --binary --timing -j 0 -Wno-fatal -Wno-WIDTH -Wno-CASEINCOMPLETE -Wno-UNOPTFLAT \
          -Wno-COMBDLY -Wno-ASCRANGE -Wno-UNSIGNED -Wno-MULTIDRIVEN -Wno-LATCH -Wno-MODDUP \
          -Wno-PINMISSING -Wno-IMPLICIT -Wno-SELRANGE -Wno-UNPACKED \
          --top-module tb_soc $(CORE_DEF) $(CORE_INC)

.PHONY: run all-cores clean
run: $(SIM) $(FW_HEX)
	mkdir -p $(RUN_DIR)
	$(if $(RM_DAT),cp $(RM_DAT) $(RUN_DIR)/)
	cd $(RUN_DIR) && $(abspath $(SIM)) +firmware=$(abspath $(FW_HEX)) +stall=$(STALL) | tee run_$(PATH_SEL)_$(STALL).log
	grep -q "RESULT: PASS" $(RUN_DIR)/run_$(PATH_SEL)_$(STALL).log

# Patched CV32E40P sources, in rtl.flist order (the simulation-only files are
# dropped, except the clock-gate model)
CV_UNIT  := $(UNITS)/custom_cv32e40p
CV_PATCH := $(CV_UNIT)/assets/simplyv_coproc_apu.patch
$(BUILD)/core/core.flist: $(CV_UNIT)/rtl.flist $(CV_PATCH)
	rm -rf $(BUILD)/core && mkdir -p $(BUILD)/core/rtl
	for f in $$(grep '^/' $(CV_UNIT)/rtl.flist | grep -v 'tb_wrapper\|tracer'); do cp $$f $(BUILD)/core/rtl/; done
	patch -p1 --batch --forward -d $(BUILD)/core/rtl < $(CV_PATCH)
	for f in $$(grep '^/' $(CV_UNIT)/rtl.flist | grep -v 'tb_wrapper\|tracer'); do \
		echo $(abspath $(BUILD))/core/rtl/$$(basename $$f); done > $@

$(SIM): $(CORE_DEP) $(SRC)
	mkdir -p $(BUILD)
	$(VERILATOR) $(VFLAGS) -Mdir $(BUILD)/obj_$(CORE)_$(NN_RM) $(CORE_SRC) $(SRC) \
		> $(BUILD)/verilator_$(CORE)_$(NN_RM).log 2>&1 || (tail -40 $(BUILD)/verilator_$(CORE)_$(NN_RM).log; false)

$(FW_ELF): fw/crt0.S fw/main.c fw/link.ld $(wildcard $(AE_COMMON)/*.h)
	mkdir -p $(BUILD)
	$(RV_PREFIX)gcc -march=$(MARCH) -mabi=ilp32 -O2 -nostartfiles -static -I$(AE_COMMON) $(FW_DEF) \
		-T fw/link.ld -o $@ fw/crt0.S fw/main.c
	$(RV_PREFIX)objdump -d $@ > $(BUILD)/fw_$(TAG).dump

$(FW_HEX): $(FW_ELF)
	$(RV_PREFIX)objcopy -O verilog $< $@

# Every core and path with the RMs of each generator: hls4ml float (h), and the
# step-18 Brevitas model through hls4ml (q) and FINN (f)
ALL_RMS ?= h q f
all-cores:
	@mkdir -p $(BUILD); set -e; for r in $(ALL_RMS); do for cp in cv32e40p:apu cv32e40p:axi ibex:axi picorv32:axi; do \
	  for st in 0 30; do \
	    c=$${cp%%:*}; p=$${cp##*:}; \
	    $(MAKE) --no-print-directory run CORE=$$c PATH_SEL=$$p NN_RM=$$r STALL=$$st > $(BUILD)/all_$${c}_$${p}_$${r}_$${st}.log 2>&1 \
	      && echo "PASS $$c $$p RM $$r stall $$st: $$(grep -o 'PASS after [0-9]* cycles' $(BUILD)/all_$${c}_$${p}_$${r}_$${st}.log)" \
	      || { echo "FAIL $$c $$p RM $$r stall $$st (see $(BUILD)/all_$${c}_$${p}_$${r}_$${st}.log)"; exit 1; }; \
	  done; done; done

clean:
	rm -rf $(BUILD)
