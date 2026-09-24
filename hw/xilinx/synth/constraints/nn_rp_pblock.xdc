# Description: Floorplan of the NN co-processor's Reconfigurable Partition
#              (DFX builds only, added by synth/tcl/dfx_setup.tcl).
#
# One rectangle, the full height of clock region X1Y0 (rows 0-49, as
# RESET_AFTER_RECONFIG requires on 7-series): slice columns X36-X57 with the
# RAMB column 1 and DSP column 1 between them (physical order X36-X47, RAMB36_X1,
# X48-X53, DSP48_X1, X54-X57). 1,100 slices, 20 DSP, 10 RAMB36.
# RM A needs 2,483 LUTs (56% of the Pblock) and 12 DSPs. Chosen because the
# non-DFX build (step 6) placed most of the RP in X1Y0 anyway.

create_pblock pblock_nn_rp
add_cells_to_pblock [get_pblocks pblock_nn_rp] [get_cells nn_coproc_u/nn_rp_u]
resize_pblock [get_pblocks pblock_nn_rp] -add {SLICE_X36Y0:SLICE_X57Y49 DSP48_X1Y0:DSP48_X1Y19 RAMB18_X1Y0:RAMB18_X1Y19 RAMB36_X1Y0:RAMB36_X1Y9}
set_property SNAPPING_MODE ON [get_pblocks pblock_nn_rp]
set_property RESET_AFTER_RECONFIG true [get_pblocks pblock_nn_rp]
