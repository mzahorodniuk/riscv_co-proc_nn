# Description: Floorplan variant "tall4" of the NN co-processor's Reconfigurable
#              Partition on the XC7A100T, for the Pblock position/size sweep
#              (scripts/pblock_sweep). Build with NN_PBLOCK=tall4.
# Size: the whole right column X1Y0-X1Y3, 6,450 slices (25,800 LUT), 160 DSP, 95 RAMB36; the static logic keeps only the left column.
# Full clock-region height (RESET_AFTER_RECONFIG on 7-series); explicit site
# ranges (a CLOCKREGION range snaps to an empty Pblock, HDPR-74). No configuration
# sites (ICAP, BSCAN, STARTUP in X0Y1, XADC in X0Y2) are in it.

create_pblock pblock_nn_rp
add_cells_to_pblock [get_pblocks pblock_nn_rp] [get_cells nn_coproc_u/nn_rp_u]
resize_pblock [get_pblocks pblock_nn_rp] -add {SLICE_X52Y0:SLICE_X81Y49 SLICE_X52Y50:SLICE_X89Y149 SLICE_X52Y150:SLICE_X81Y199}
resize_pblock [get_pblocks pblock_nn_rp] -add {DSP48_X1Y0:DSP48_X2Y79}
resize_pblock [get_pblocks pblock_nn_rp] -add {RAMB18_X1Y0:RAMB18_X2Y19 RAMB18_X1Y20:RAMB18_X3Y59 RAMB18_X1Y60:RAMB18_X2Y79}
resize_pblock [get_pblocks pblock_nn_rp] -add {RAMB36_X1Y0:RAMB36_X2Y9 RAMB36_X1Y10:RAMB36_X3Y29 RAMB36_X1Y30:RAMB36_X2Y39}
# X1Y3 holds the PCIe hard block (slices X66-X71 Y150-Y174 are missing):
# range it too, or DRC HDPR-45 warns about routability
resize_pblock [get_pblocks pblock_nn_rp] -add {PCIE_X0Y0:PCIE_X0Y0}
set_property SNAPPING_MODE ON [get_pblocks pblock_nn_rp]
set_property RESET_AFTER_RECONFIG true [get_pblocks pblock_nn_rp]
