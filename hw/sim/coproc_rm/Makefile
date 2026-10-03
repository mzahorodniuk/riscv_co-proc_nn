# Description: Verilator unit test of one network RM (nn_ae/nn_rp.sv with
#              rm_<NN_RM>/nn_weights_pkg.sv) behind the static shim.
#
#   make NN_RM=a     build and run against vectors_a.txt
#   make NN_RM=b
#   make NN_RM=c     RM C: another network shape (21-24-12-3-12-24-21)
#   make vectors     re-export all RMs (needs the Python reference's venv)
#
# vectors_<rm>.txt, fvectors_<rm>.txt (raw windows for the feature ops) and the
# weight packages come from sw/host/nn_rm_export.py.

SHELL := /bin/bash

ROOT      := $(abspath ../../..)
COPROC    := $(ROOT)/hw/xilinx/rtl/coproc
BUILD     := build

NN_RM     ?= a
VERILATOR ?= verilator
REF_PY    ?= $(HOME)/maintenance_prediction/.venv/bin/python

SRC := $(COPROC)/nn_coproc_pkg.sv $(COPROC)/rm_$(NN_RM)/nn_weights_pkg.sv \
       $(COPROC)/nn_ae/nn_feat.sv $(COPROC)/nn_ae/nn_rp.sv $(COPROC)/nn_coproc_top.sv tb_rm.sv
SIM := $(BUILD)/obj_$(NN_RM)/Vtb_rm

VFLAGS := --binary --timing -j 0 -Wno-fatal -Wno-WIDTH --top-module tb_rm

.PHONY: all run lint vectors clean
all: run

$(SIM): $(SRC)
	mkdir -p $(BUILD)
	$(VERILATOR) $(VFLAGS) -Mdir $(BUILD)/obj_$(NN_RM) $(SRC) \
		> $(BUILD)/verilator_$(NN_RM).log 2>&1 || (tail -40 $(BUILD)/verilator_$(NN_RM).log; false)

run: $(SIM) vectors_$(NN_RM).txt fvectors_$(NN_RM).txt
	$(SIM) +vectors=vectors_$(NN_RM).txt +fvectors=fvectors_$(NN_RM).txt

lint:
	$(VERILATOR) --lint-only -Wall -Wno-fatal --top-module nn_coproc_top $(filter-out tb_rm.sv,$(SRC)) 2>&1 \
		| grep -E '^%(Error|Warning)' || true

vectors:
	$(REF_PY) $(ROOT)/sw/host/nn_rm_export.py --rm a
	$(REF_PY) $(ROOT)/sw/host/nn_rm_export.py --rm b --model models/quantized/daeparam_mxfp8_e4m3.pt
	$(REF_PY) $(ROOT)/sw/host/nn_rm_export.py --rm c --model sw/host/models/daearch_c.pt \
		--dims 21-24-12-3-12-24-21

clean:
	rm -rf $(BUILD)
