# Description: Floorplan variant "tight2" of the NN co-processor's Reconfigurable
#              Partition on the XC7A100T, for the Pblock position/size sweep
#              (scripts/pblock_sweep). Build with NN_PBLOCK=tight2.
# Size: clock regions X1Y1-X1Y2 only, 3,800 slices, 80 DSP, 60 RAMB36.
# Full clock-region height (RESET_AFTER_RECONFIG on 7-series); explicit site
# ranges (a CLOCKREGION range snaps to an empty Pblock, HDPR-74). No configuration
# sites (ICAP, BSCAN, STARTUP in X0Y1, XADC in X0Y2) are in it.

create_pblock pblock_nn_rp
add_cells_to_pblock [get_pblocks pblock_nn_rp] [get_cells nn_coproc_u/nn_rp_u]
resize_pblock [get_pblocks pblock_nn_rp] -add {SLICE_X52Y50:SLICE_X89Y149}
resize_pblock [get_pblocks pblock_nn_rp] -add {DSP48_X1Y20:DSP48_X2Y59}
resize_pblock [get_pblocks pblock_nn_rp] -add {RAMB18_X1Y20:RAMB18_X3Y59}
resize_pblock [get_pblocks pblock_nn_rp] -add {RAMB36_X1Y10:RAMB36_X3Y29}
set_property SNAPPING_MODE ON [get_pblocks pblock_nn_rp]
set_property RESET_AFTER_RECONFIG true [get_pblocks pblock_nn_rp]
