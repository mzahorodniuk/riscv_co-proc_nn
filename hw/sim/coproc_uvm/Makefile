# Description: UVM bench of one network RM behind the static shim (tb_top.sv,
#              nn_uvm_pkg.sv), on the Vivado simulator (xsim, with its
#              precompiled UVM 1.2). The same DUT and golden vectors as
#              ../coproc_rm, checked by a scoreboard instead of a directed bench.
#
#   make                             nn_smoke_test on RM Q
#   make TEST=nn_vector_test N=1000  the first 1000 golden vectors (N=0: all)
#   make TEST=nn_rand_test SEED=7    constrained-random traffic, seed 7
#   make regress                     smoke, vector and rand x SEEDS, one line each
#   make cov                         HTML coverage report of every run so far
#   make waves TEST=...              run with every signal logged to a .wdb
#   make NN_RM=f ...                 RM F (FINN) instead of RM Q (hls4ml)
#
# VERBOSITY  UVM_NONE | UVM_LOW (default) | UVM_MEDIUM | UVM_HIGH (every transaction)

SHELL := /bin/bash

ROOT      := $(abspath ../../..)
COPROC    := $(ROOT)/hw/xilinx/rtl/coproc
HERE      := $(abspath .)

NN_RM     ?= q
TEST      ?= nn_smoke_test
SEED      ?= 1
N         ?=
VERBOSITY ?= UVM_LOW
SEEDS     ?= 1 2 3 4 5

VIVADO_DIR ?= $(if $(XILINX_VIVADO),$(XILINX_VIVADO),/tools/Xilinx/Vivado/2024.2)
XVLOG := $(VIVADO_DIR)/bin/xvlog
XELAB := $(VIVADO_DIR)/bin/xelab
XSIM  := $(VIVADO_DIR)/bin/xsim
XCRG  := $(VIVADO_DIR)/bin/xcrg

include $(ROOT)/hw/sim/rm_files.mk

VECTORS := $(ROOT)/hw/sim/coproc_rm/vectors_$(NN_RM).txt
BUILD   := build/$(NN_RM)
SNAP    := tb_top

# Packages first; modules may come in any order
SV_SRC := $(COPROC)/nn_coproc_pkg.sv $(filter %.sv,$(RM_SRC)) $(COPROC)/nn_coproc_top.sv \
          $(HERE)/nn_apu_if.sv $(HERE)/nn_uvm_pkg.sv $(HERE)/tb_top.sv
V_SRC  := $(filter %.v,$(RM_SRC))
TB_INC := $(wildcard $(HERE)/uvm/*.svh)

RUN_LOG = $(TEST)_$(SEED).log
PLUSARGS = -testplusarg UVM_TESTNAME=$(TEST) -testplusarg UVM_VERBOSITY=$(VERBOSITY) \
           -testplusarg VECTORS=$(VECTORS) $(if $(N),-testplusarg N=$(N)) \
           -testplusarg UVM_MAX_QUIT_COUNT=20 -sv_seed $(SEED)

# What a run prints from log $(1): errors, the components' summaries, UVM's counts
summary = grep -E '^UVM_(WARNING|ERROR|FATAL) [/@]|@ [0-9]+: .*\[(GOLDEN|SB|COV|TEST)\]|^UVM_(ERROR|FATAL) :' $(1) \
          | sed -E 's/^(UVM_[A-Z]+) [^ ]*\/([^/(]+\([0-9]+\))/\1 \2/'

.PHONY: all run regress cov waves clean
all: run

# 1. Compile: every source into the work library (xsim.dir/work)
$(BUILD)/.compiled: $(SV_SRC) $(V_SRC) $(TB_INC)
	@echo "xvlog  $(words $(V_SRC) $(SV_SRC)) files -> $(BUILD)/xsim.dir/work"
	@mkdir -p $(BUILD)
	@cd $(BUILD) && $(XVLOG) $(V_SRC) > xvlog_v.log 2>&1 || (tail -30 xvlog_v.log; false)
	@cd $(BUILD) && $(XVLOG) -sv -L uvm -i $(HERE) $(SV_SRC) > xvlog_sv.log 2>&1 \
		|| (grep -E 'ERROR|WARNING' xvlog_sv.log | head -30; false)
	@$(if $(RM_DAT),cp $(RM_DAT) $(BUILD)/)
	@touch $@

# 2. Elaborate: link tb_top, the DUT and UVM into a simulation snapshot
$(BUILD)/.elab: $(BUILD)/.compiled
	@echo "xelab  tb_top + uvm -> snapshot $(SNAP)"
	@cd $(BUILD) && $(XELAB) -L uvm --timescale 1ns/1ps -s $(SNAP) work.tb_top \
		> xelab.log 2>&1 || (grep -E 'ERROR' xelab.log | head -30; false)
	@touch $@

$(BUILD)/.elab_dbg: $(BUILD)/.compiled
	@echo "xelab  tb_top + uvm -> snapshot $(SNAP)_dbg (waveform access)"
	@cd $(BUILD) && $(XELAB) -L uvm --timescale 1ns/1ps -debug typical -s $(SNAP)_dbg work.tb_top \
		> xelab_dbg.log 2>&1 || (grep -E 'ERROR' xelab_dbg.log | head -30; false)
	@touch $@

# 3. Simulate: the test is picked at run time, no rebuild per test or seed
run: $(BUILD)/.elab
	@echo "xsim   $(TEST) seed $(SEED) -> $(BUILD)/$(RUN_LOG)"
	@cd $(BUILD) && $(XSIM) $(SNAP) -R $(PLUSARGS) -cov_db_name $(TEST)_$(SEED) \
		-log $(RUN_LOG) > /dev/null; \
	$(call summary,$(RUN_LOG)); \
	grep -q 'TEST PASSED' $(RUN_LOG)

regress: $(BUILD)/.elab
	@fail=0; \
	for t in nn_smoke_test nn_vector_test $(addprefix nn_rand_test:,$(SEEDS)); do \
		test=$${t%%:*}; seed=1; [[ $$t == *:* ]] && seed=$${t##*:}; \
		if $(MAKE) -s run TEST=$$test SEED=$$seed VERBOSITY=UVM_NONE > /dev/null 2>&1; \
		then r=PASS; else r=FAIL; fail=1; fi; \
		printf '%-16s seed %-4s %s  (%s)\n' $$test $$seed $$r $(BUILD)/$${test}_$${seed}.log; \
	done; exit $$fail

# 4. Coverage: merge the functional coverage of every run into one report
cov:
	cd $(BUILD) && $(XCRG) -dir xsim.covdb -report_format html -report_dir cov_report > xcrg.log 2>&1 \
		|| (tail -20 xcrg.log; false)
	@echo "open $(abspath $(BUILD))/cov_report/functionalCoverageReport/dashboard.html"

waves: $(BUILD)/.elab_dbg
	echo 'log_wave -recursive *; run all; quit' > $(BUILD)/waves.tcl
	cd $(BUILD) && $(XSIM) $(SNAP)_dbg -tclbatch waves.tcl -wdb $(TEST)_$(SEED).wdb $(PLUSARGS) \
		-log $(RUN_LOG) > /dev/null
	@echo "view: $(XSIM) --gui $(abspath $(BUILD))/$(TEST)_$(SEED).wdb"

clean:
	rm -rf build
