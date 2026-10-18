# Description: Verilator unit test of one network RM (nn_ae/nn_rp.sv with
#              rm_<NN_RM>/nn_weights_pkg.sv) behind the static shim.
#
#   make NN_RM=a     build and run against vectors_a.txt
#   make NN_RM=b
#   make NN_RM=c     RM C: another network shape (21-24-12-3-12-24-21)
#   make NN_RM=h     RM H: the hls4ml network (nn_hls/nn_rp.sv + rm_h/hls/*.v)
#   make NN_RM=q     RM Q: the Brevitas QONNX network through hls4ml (step 18)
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
HLS_PY    ?= $(HOME)/.venvs/hls4ml/bin/python

# An RM with an hls/ directory is an HLS network RM (step 15): its generated
# Verilog and the nn_hls wrapper instead of the hand-written datapath. The HLS
# ROMs load ./<rom>.dat, so the simulation runs from a directory holding them.
HLS_DIR := $(wildcard $(COPROC)/rm_$(NN_RM)/hls)
ifneq ($(HLS_DIR),)
RP_SRC  := $(sort $(wildcard $(HLS_DIR)/*.v)) $(COPROC)/nn_hls/nn_rp.sv
HLS_DAT := $(wildcard $(HLS_DIR)/*.dat)
else
RP_SRC  := $(COPROC)/nn_ae/nn_rp.sv
HLS_DAT :=
endif
SRC := $(COPROC)/nn_coproc_pkg.sv $(COPROC)/rm_$(NN_RM)/nn_weights_pkg.sv \
       $(COPROC)/nn_ae/nn_feat.sv $(RP_SRC) $(COPROC)/nn_coproc_top.sv tb_rm.sv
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
	$(if $(HLS_DAT),cp $(HLS_DAT) $(RUN_DIR)/)
	cd $(RUN_DIR) && $(abspath $(SIM)) +vectors=$(abspath vectors_$(NN_RM).txt) \
		+fvectors=$(abspath fvectors_$(NN_RM).txt)

lint:
	$(VERILATOR) --lint-only -Wall -Wno-fatal --top-module nn_coproc_top $(filter-out tb_rm.sv,$(SRC)) 2>&1 \
		| grep -E '^%(Error|Warning)' || true

vectors:
	$(REF_PY) $(ROOT)/sw/host/nn_rm_export.py --rm a
	$(REF_PY) $(ROOT)/sw/host/nn_rm_export.py --rm b --model models/quantized/daeparam_mxfp8_e4m3.pt
	$(REF_PY) $(ROOT)/sw/host/nn_rm_export.py --rm c --model sw/host/models/daearch_c.pt \
		--dims 21-24-12-3-12-24-21
	$(HLS_PY) $(ROOT)/sw/host/nn_hls_export.py --rm h
	$(HLS_PY) $(ROOT)/sw/host/nn_hls_export.py --rm q --qonnx $(ROOT)/sw/host/models/qonnx/daeparam_fhi_w8a8.qonnx

clean:
	rm -rf $(BUILD)
