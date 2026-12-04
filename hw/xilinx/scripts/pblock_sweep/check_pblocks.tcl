# Description: Dry check of the Pblock variants on the synthesized static
#              design with RM Q's netlist in the RP. For each variant: the sites
#              the snapped Pblock holds, its grid ranges and the DFX DRCs.
#   vivado -mode batch -source check_pblocks.tcl -tclargs <synth dcp> <rm dcp> <out dir> <xdc>...

lassign $argv synth_dcp rm_dcp out
set xdcs [lrange $argv 3 end]
open_checkpoint $synth_dcp
read_checkpoint -cell nn_coproc_u/nn_rp_u $rm_dcp
set_property HD.RECONFIGURABLE true [get_cells nn_coproc_u/nn_rp_u]
file mkdir $out
foreach x $xdcs {
    set v [regsub {^nn_rp_pblock_xc7a100t_(.*)\.xdc$} [file tail $x] {\1}]
    foreach pb [get_pblocks -quiet] { delete_pblocks $pb }
    read_xdc $x
    set pb [get_pblocks pblock_nn_rp]
    report_utilization -pblocks $pb -file $out/pblock_$v.rpt
    report_drc -checks [get_drc_checks -quiet {HDPR-* HDPRA-*}] -file $out/drc_$v.rpt
    set n [llength [get_drc_violations -quiet]]
    puts "CHECK $v GRID_RANGES [get_property GRID_RANGES $pb] DRC_VIOLATIONS $n"
}
