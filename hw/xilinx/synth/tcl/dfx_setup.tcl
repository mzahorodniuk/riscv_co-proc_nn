# Description: Turn the project into a Dynamic Function eXchange (DFX) project
#              with one Reconfigurable Partition, the NN co-processor's nn_rp
#              (nn_coproc_u/nn_rp_u). Sourced by build_bitstream.tcl when DFX=1,
#              after lint and RTL elaboration, with the first RM of NN_RMS in
#              sources_1 (add_xilinx_sources.tcl added it as NN_RM).
#
#              Reconfigurable Modules: every RM in NN_RMS (default "q f h"), plus a
#              greybox. The first RM is implemented with the static design in
#              impl_1; the others and the greybox are child runs impl_<rm> and
#              impl_grey, which reuse impl_1's static routing. Each run writes a
#              full bitstream and a partial one for the RP.
# Env:
#    NN_RMS   RMs to build (hw/xilinx/rtl/coproc/rm_<rm>), default "q f h"
#    XILINX_PART_NUMBER   picks the floorplan
#    NN_PBLOCK            floorplan variant: nn_rp_pblock_<device>_<NN_PBLOCK>.xdc, default
#                         "wide" (XC7A100T: three clock regions, for the generated RMs)

set rp_cell   nn_coproc_u/nn_rp_u
set coproc    $::env(XILINX_ROOT)/rtl/coproc
set rm_list   $::env(NN_RMS)
set rm_first  [lindex $rm_list 0]

set_property PR_FLOW 1 [current_project]

# Partition definition and the first RM, taken over from sources_1
create_partition_def -name nn_pd -module nn_rp
create_reconfig_module -name rm_${rm_first} -partition_def [get_partition_defs nn_pd] -define_from nn_rp

# The other RMs (hls4ml or FINN), each with the HLS feature unit
proc nn_rm_files { coproc rm } {
    set feat [list {*}[lsort [glob $coproc/feat_hls/*.v]] $coproc/feat_hls/nn_feat_hls.sv]
    # hls4ml network RM (steps 15, 18): generated Verilog + the nn_hls wrapper
    if { [file isdirectory $coproc/rm_${rm}/hls] } {
        return [list $coproc/nn_coproc_pkg.sv $coproc/rm_${rm}/nn_weights_pkg.sv \
                     {*}[lsort [glob $coproc/rm_${rm}/hls/*.v]] {*}$feat $coproc/nn_hls/nn_rp.sv]
    }
    # FINN network RM (step 18): the FINN design, its stream adapter nn_top, the nn_hls wrapper
    if { [file isdirectory $coproc/rm_${rm}/finn] } {
        return [list $coproc/nn_coproc_pkg.sv $coproc/rm_${rm}/nn_weights_pkg.sv \
                     {*}[lsort [glob $coproc/rm_${rm}/finn/*.sv]] $coproc/nn_finn/nn_top.sv \
                     {*}$feat $coproc/nn_hls/nn_rp.sv]
    }
    error "rm_${rm}: no hls/ or finn/"
}
foreach rm [lrange $rm_list 1 end] {
    create_reconfig_module -name rm_${rm} -partition_def [get_partition_defs nn_pd] -top nn_rp
    add_files -norecurse -of_objects [get_reconfig_modules rm_${rm}] [nn_rm_files $coproc $rm]
}

# Configurations and implementation runs
foreach rm $rm_list {
    create_pr_configuration -name cfg_${rm} -partitions [list ${rp_cell}:rm_${rm}]
}
create_pr_configuration -name cfg_grey -greyboxes [list $rp_cell]

set_property PR_CONFIGURATION cfg_${rm_first} [get_runs impl_1]
set ::dfx_child_runs {}
foreach cfg [concat [lrange $rm_list 1 end] grey] {
    create_run impl_${cfg} -parent_run impl_1 -flow {Vivado Implementation 2024} -pr_config cfg_${cfg}
    lappend ::dfx_child_runs impl_${cfg}
}
set ::dfx_rm_synth_runs [lmap rm $rm_list {string cat rm_${rm}_synth_1}]

# Floorplan: nn_rp_pblock_<device>_<NN_PBLOCK>.xdc (only xc7a100t_wide so far)
if { [info exists ::env(NN_PBLOCK)] && $::env(NN_PBLOCK) ne "" } { set variant $::env(NN_PBLOCK) } else { set variant wide }
if { ![regexp {^(xc7[a-z]\d+t)} $::env(XILINX_PART_NUMBER) -> device] } {
    error "\[DFX\] no floorplan for part $::env(XILINX_PART_NUMBER)"
}
set pblock_xdc $::env(XILINX_ROOT)/synth/constraints/nn_rp_pblock_${device}_${variant}.xdc
if { ![file exists $pblock_xdc] } { error "\[DFX\] no floorplan $pblock_xdc" }
add_files -fileset constrs_1 -norecurse $pblock_xdc
puts "\[DFX\] floorplan $pblock_xdc"

puts "\[DFX\] RP $rp_cell, RMs $rm_list + greybox"
puts "\[DFX\] synthesis runs: synth_1 $::dfx_rm_synth_runs"
puts "\[DFX\] implementation runs: impl_1 (rm_${rm_first}) $::dfx_child_runs"
