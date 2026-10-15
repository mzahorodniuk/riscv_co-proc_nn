# Description: Floorplan of the NN co-processor's Reconfigurable Partition
#              (DFX builds only, added by synth/tcl/dfx_setup.tcl).
#
# One rectangle, the full height of clock region X1Y0 (rows 0-49, as
# RESET_AFTER_RECONFIG requires on 7-series): slice columns X36-X61 with the
# RAMB column 1 and DSP column 1 between them. With SNAPPING_MODE the range
# X36-X61 is kept whole (the earlier X36-X57 snapped to X36-X55): 1,300 slices,
# 5,200 LUTs, 20 DSP.
# Step 11 widened it from 1,000 slices: RM A with the feature unit (3,628 LUTs
# after the feature unit's area reductions, 20 DSPs) did not pack into 1,000
# slices; without features RM A needs 2,418 LUTs and 12 DSPs.

create_pblock pblock_nn_rp
add_cells_to_pblock [get_pblocks pblock_nn_rp] [get_cells nn_coproc_u/nn_rp_u]
resize_pblock [get_pblocks pblock_nn_rp] -add {SLICE_X36Y0:SLICE_X61Y49 DSP48_X1Y0:DSP48_X1Y19 RAMB18_X1Y0:RAMB18_X1Y19 RAMB36_X1Y0:RAMB36_X1Y9}
set_property SNAPPING_MODE ON [get_pblocks pblock_nn_rp]
set_property RESET_AFTER_RECONFIG true [get_pblocks pblock_nn_rp]
