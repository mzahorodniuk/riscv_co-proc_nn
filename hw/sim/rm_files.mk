# Description: Sources of one NN co-processor RM for the Verilator benches
#              (coproc_rm, coproc_soc), the same choice as the Vivado scripts
#              (hw/xilinx/synth/tcl/add_xilinx_sources.tcl, dfx_setup.tcl).
#
#   in:  COPROC (hw/xilinx/rtl/coproc), NN_RM (h, q, f)
#   out: RM_SRC  sources from the weight package to the RP (no nn_coproc_pkg.sv)
#        RM_DAT  files the generated RTL reads at elaboration ($readmemh), to be
#                copied into the simulation's run directory
#
# rm_<x>/hls/*.v           hls4ml network RM (h, q): nn_hls/nn_rp.sv around nn_top
# rm_<x>/finn/*.sv         FINN network RM (f): nn_hls/nn_rp.sv around the stream
#                          adapter nn_finn/nn_top.sv and finn_design
#
# Every RM gets the feature unit (module nn_feat): the Vitis HLS kernel
# feat_hls/feat_top*.v in its wrapper feat_hls/nn_feat_hls.sv.

FEAT_SRC := $(sort $(wildcard $(COPROC)/feat_hls/*.v)) $(COPROC)/feat_hls/nn_feat_hls.sv

RM_DIR  := $(COPROC)/rm_$(NN_RM)
RM_HLS  := $(wildcard $(RM_DIR)/hls)
RM_FINN := $(wildcard $(RM_DIR)/finn)

ifneq ($(RM_HLS),)
RM_SRC  := $(RM_DIR)/nn_weights_pkg.sv $(FEAT_SRC) \
           $(sort $(wildcard $(RM_HLS)/*.v)) $(COPROC)/nn_hls/nn_rp.sv
RM_DAT  := $(wildcard $(RM_HLS)/*.dat)
else ifneq ($(RM_FINN),)
RM_SRC  := $(RM_DIR)/nn_weights_pkg.sv $(FEAT_SRC) \
           $(sort $(wildcard $(RM_FINN)/*.sv)) $(COPROC)/nn_finn/nn_top.sv $(COPROC)/nn_hls/nn_rp.sv
RM_DAT  := $(wildcard $(RM_FINN)/*.dat)
else
$(error NN_RM=$(NN_RM): no rm_$(NN_RM)/hls or rm_$(NN_RM)/finn in $(COPROC))
endif
