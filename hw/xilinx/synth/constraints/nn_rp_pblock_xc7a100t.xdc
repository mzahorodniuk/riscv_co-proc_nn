# Description: Floorplan of the NN co-processor's Reconfigurable Partition on
#              the XC7A100T (Nexys A7-100T; DFX builds only, chosen by
#              synth/tcl/dfx_setup.tcl from the part number).
#
# The whole clock region X1Y1 (rows 50-99, the full height RESET_AFTER_RECONFIG
# needs on 7-series): slice columns X52-X89 with DSP columns 1 and 2 and RAMB
# columns 1 and 2. 1,900 slices (7,600 LUTs), 40 DSP, 20 RAMB36: about twice
# the Arty's Pblock, as room for wider RMs and the feature-extraction ops. No
# configuration sites (ICAP, BSCAN, STARTUP, XADC) are in this region.

create_pblock pblock_nn_rp
add_cells_to_pblock [get_pblocks pblock_nn_rp] [get_cells nn_coproc_u/nn_rp_u]
resize_pblock [get_pblocks pblock_nn_rp] -add {CLOCKREGION_X1Y1:CLOCKREGION_X1Y1}
set_property SNAPPING_MODE ON [get_pblocks pblock_nn_rp]
set_property RESET_AFTER_RECONFIG true [get_pblocks pblock_nn_rp]
