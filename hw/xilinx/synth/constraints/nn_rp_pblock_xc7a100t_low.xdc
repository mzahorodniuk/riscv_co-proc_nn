# Description: Floorplan variant "low" of the NN co-processor's Reconfigurable
#              Partition on the XC7A100T, for the Pblock position/size sweep
#              (scripts/pblock_sweep). Build with NN_PBLOCK=low.
# Position: the bottom row X0Y0 + X1Y0 plus X1Y1, 5,800 slices (23,200 LUT), 100 DSP, 60 RAMB36.
# Full clock-region height (RESET_AFTER_RECONFIG on 7-series); explicit site
# ranges (a CLOCKREGION range snaps to an empty Pblock, HDPR-74). No configuration
# sites (ICAP, BSCAN, STARTUP in X0Y1, XADC in X0Y2) are in it.

create_pblock pblock_nn_rp
add_cells_to_pblock [get_pblocks pblock_nn_rp] [get_cells nn_coproc_u/nn_rp_u]
resize_pblock [get_pblocks pblock_nn_rp] -add {SLICE_X0Y0:SLICE_X81Y49 SLICE_X52Y50:SLICE_X89Y99}
resize_pblock [get_pblocks pblock_nn_rp] -add {DSP48_X0Y0:DSP48_X2Y19 DSP48_X1Y20:DSP48_X2Y39}
resize_pblock [get_pblocks pblock_nn_rp] -add {RAMB18_X0Y0:RAMB18_X2Y19 RAMB18_X1Y20:RAMB18_X3Y39}
resize_pblock [get_pblocks pblock_nn_rp] -add {RAMB36_X0Y0:RAMB36_X2Y9 RAMB36_X1Y10:RAMB36_X3Y19}
set_property SNAPPING_MODE ON [get_pblocks pblock_nn_rp]
set_property RESET_AFTER_RECONFIG true [get_pblocks pblock_nn_rp]
