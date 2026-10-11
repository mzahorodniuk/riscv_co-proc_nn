# Description: Wide floorplan of the NN co-processor's Reconfigurable Partition
#              on the XC7A100T, for the hls4ml RM H (step 15). DFX builds with
#              NN_PBLOCK=wide only (synth/tcl/dfx_setup.tcl); the default stays
#              nn_rp_pblock_xc7a100t.xdc (one clock region).
#
# Clock regions X1Y0, X1Y1 and X1Y2 (rows 0-149, each at full height as
# RESET_AFTER_RECONFIG needs on 7-series):
#   X1Y0  SLICE_X52-X81  1,500 slices, DSP columns 1-2, RAMB columns 1-2
#   X1Y1  SLICE_X52-X89  1,900 slices, DSP columns 1-2, RAMB columns 1-3
#   X1Y2  SLICE_X52-X89  1,900 slices, DSP columns 1-2, RAMB columns 1-3
# 5,300 slices (21,200 LUTs), 120 DSP, 80 RAMB36. RM H needs about 14,200 LUTs
# and 65 DSPs (hls4ml core 10,580 LUT / 57 DSP out of context, nn_feat 3,126 /
# 8), more than one or two regions hold at a fill DFX can place.
# No configuration sites (ICAP, BSCAN, STARTUP, XADC) are in these regions: they
# are in X0Y1 and X0Y2.
# Explicit site ranges: a CLOCKREGION range snaps to an empty Pblock (HDPR-74).

create_pblock pblock_nn_rp
add_cells_to_pblock [get_pblocks pblock_nn_rp] [get_cells nn_coproc_u/nn_rp_u]
resize_pblock [get_pblocks pblock_nn_rp] -add {SLICE_X52Y0:SLICE_X81Y49 SLICE_X52Y50:SLICE_X89Y149}
resize_pblock [get_pblocks pblock_nn_rp] -add {DSP48_X1Y0:DSP48_X2Y59}
resize_pblock [get_pblocks pblock_nn_rp] -add {RAMB18_X1Y0:RAMB18_X2Y19 RAMB18_X1Y20:RAMB18_X3Y59}
resize_pblock [get_pblocks pblock_nn_rp] -add {RAMB36_X1Y0:RAMB36_X2Y9 RAMB36_X1Y10:RAMB36_X3Y29}
set_property SNAPPING_MODE ON [get_pblocks pblock_nn_rp]
set_property RESET_AFTER_RECONFIG true [get_pblocks pblock_nn_rp]
