# Description: Verilator unit test of one network RM (an hls4ml or FINN RM with
#              the HLS feature unit) behind the static shim.
#
#   make NN_RM=q     RM Q: the Brevitas QONNX network through hls4ml (step 18)
#   make NN_RM=f     RM F: the same network through FINN (nn_finn/nn_top.sv + rm_f/finn/*.v)
#   make NN_RM=h     RM H: the float model through hls4ml (nn_hls/nn_rp.sv + rm_h/hls/*.v)
#   make vectors     re-export all RMs (needs the hls4ml venv and the Python reference's)
#
# vectors_<rm>.txt, fvectors_<rm>.txt (raw windows for the feature ops) and the
# weight packages come from sw/host/nn_hls_export.py and nn_finn_export.py.

SHELL := /bin/bash

ROOT      := $(abspath ../../..)
COPROC    := $(ROOT)/hw/xilinx/rtl/coproc
BUILD     := build

NN_RM     ?= q
VERILATOR ?= verilator
REF_PY    ?= $(HOME)/maintenance_prediction/.venv/bin/python
HLS_PY    ?= $(HOME)/.venvs/hls4ml/bin/python

# The RM's sources (hls4ml or FINN; hw/sim/rm_files.mk).
# Generated ROMs may load ./<rom>.dat, so the simulation runs from a directory
# holding them.
include $(ROOT)/hw/sim/rm_files.mk
SRC := $(COPROC)/nn_coproc_pkg.sv $(RM_SRC) $(COPROC)/nn_coproc_top.sv tb_rm.sv
SIM := $(BUILD)/obj_$(NN_RM)/Vtb_rm
RUN_DIR := $(BUILD)/run_$(NN_RM)

VFLAGS := --binary --timing -j 0 -Wno-fatal -Wno-WIDTH --top-module tb_rm

.PHONY: all run lint vectors clean
all: run

$(SIM): $(SRC)
	mkdir -p $(BUILD)
	$(VERILATOR) $(VFLAGS) -Mdir $(BUILD)/obj_$(NN_RM) $(SRC) \
		> $(BUILD)/verilator_$(NN_RM).log 2>&1 || (tail -40 $(BUILD)/verilator_$(NN_RM).log; false)

run: $(SIM) vectors_$(NN_RM).txt fvectors_$(NN_RM).txt
	mkdir -p $(RUN_DIR)
	$(if $(RM_DAT),cp $(RM_DAT) $(RUN_DIR)/)
	cd $(RUN_DIR) && $(abspath $(SIM)) +vectors=$(abspath vectors_$(NN_RM).txt) \
		+fvectors=$(abspath fvectors_$(NN_RM).txt)

lint:
	$(VERILATOR) --lint-only -Wall -Wno-fatal --top-module nn_coproc_top $(filter-out tb_rm.sv,$(SRC)) 2>&1 \
		| grep -E '^%(Error|Warning)' || true

vectors:
	$(HLS_PY) $(ROOT)/sw/host/nn_hls_export.py --rm h
	$(HLS_PY) $(ROOT)/sw/host/nn_hls_export.py --rm q --qonnx $(ROOT)/sw/host/models/qonnx/daeparam_fhi_w8a8.qonnx
	@# RM F from the last FINN build (hw/xilinx/finn/run.sh, Docker, about 15 minutes)
	$(REF_PY) $(ROOT)/sw/host/nn_finn_export.py --rm f

clean:
	rm -rf $(BUILD)
