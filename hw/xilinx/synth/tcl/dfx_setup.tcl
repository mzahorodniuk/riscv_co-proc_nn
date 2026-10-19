# Description: Turn the project into a Dynamic Function eXchange (DFX) project
#              with one Reconfigurable Partition, the NN co-processor's nn_rp
#              (nn_coproc_u/nn_rp_u). Sourced by build_bitstream.tcl when DFX=1,
#              after lint and RTL elaboration, with the first RM of NN_RMS in
#              sources_1 (add_xilinx_sources.tcl added it as NN_RM).
#
#              Reconfigurable Modules: every RM in NN_RMS (default "a b c"), plus a
#              greybox. The first RM is implemented with the static design in
#              impl_1; the others and the greybox are child runs impl_<rm> and
#              impl_grey, which reuse impl_1's static routing. Each run writes a
#              full bitstream and a partial one for the RP.
# Env:
#    NN_RMS   RMs to build (hw/xilinx/rtl/coproc/rm_<rm>), default "a b c"
#    XILINX_PART_NUMBER   picks the floorplan
#    NN_PBLOCK            optional floorplan variant: nn_rp_pblock_<device>_<NN_PBLOCK>.xdc
#                         (e.g. "wide" on the XC7A100T, three clock regions for RM H)

set rp_cell   nn_coproc_u/nn_rp_u
set coproc    $::env(XILINX_ROOT)/rtl/coproc
set rm_list   $::env(NN_RMS)
set rm_first  [lindex $rm_list 0]

set_property PR_FLOW 1 [current_project]

# Partition definition and the first RM, taken over from sources_1
create_partition_def -name nn_pd -module nn_rp
create_reconfig_module -name rm_${rm_first} -partition_def [get_partition_defs nn_pd] -define_from nn_rp

# The other RMs; their feature unit as the first one's (FEAT=rtl|hls, add_xilinx_sources.tcl)
proc nn_feat_files { coproc } {
    if { [info exists ::env(FEAT)] && $::env(FEAT) == "hls" } {
        return [list {*}[lsort [glob $coproc/feat_hls/*.v]] $coproc/feat_hls/nn_feat_hls.sv]
    }
    return [list $coproc/nn_ae/nn_feat.sv]
}
proc nn_rm_files { coproc rm } {
    if { [file exists $coproc/rm_${rm}/nn_rp.sv] } {
        return [list $coproc/nn_coproc_pkg.sv $coproc/rm_${rm}/nn_rp.sv]
    }
    # HLS network RM (step 15): generated Verilog + the nn_hls wrapper
    if { [file isdirectory $coproc/rm_${rm}/hls] } {
        return [list $coproc/nn_coproc_pkg.sv $coproc/rm_${rm}/nn_weights_pkg.sv \
                     {*}[lsort [glob $coproc/rm_${rm}/hls/*.v]] \
                     {*}[nn_feat_files $coproc] $coproc/nn_hls/nn_rp.sv]
    }
    # FINN network RM (step 18): the FINN design, its stream adapter nn_top, the nn_hls wrapper
    if { [file isdirectory $coproc/rm_${rm}/finn] } {
        return [list $coproc/nn_coproc_pkg.sv $coproc/rm_${rm}/nn_weights_pkg.sv \
                     {*}[lsort [glob $coproc/rm_${rm}/finn/*.sv]] $coproc/nn_finn/nn_top.sv \
                     {*}[nn_feat_files $coproc] $coproc/nn_hls/nn_rp.sv]
    }
    return [list $coproc/nn_coproc_pkg.sv $coproc/rm_${rm}/nn_weights_pkg.sv \
                 {*}[nn_feat_files $coproc] $coproc/nn_ae/nn_rp.sv]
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

# Floorplan: nn_rp_pblock_<device>.xdc if there is one for this part
# (e.g. xc7a100t), otherwise nn_rp_pblock.xdc (the Arty's XC7A35T)
set pblock_xdc $::env(XILINX_ROOT)/synth/constraints/nn_rp_pblock.xdc
if { [regexp {^(xc7[a-z]\d+t)} $::env(XILINX_PART_NUMBER) -> device] } {
    set dev_xdc $::env(XILINX_ROOT)/synth/constraints/nn_rp_pblock_${device}.xdc
    if { [info exists ::env(NN_PBLOCK)] && $::env(NN_PBLOCK) ne "" } {
        set dev_xdc $::env(XILINX_ROOT)/synth/constraints/nn_rp_pblock_${device}_$::env(NN_PBLOCK).xdc
        if { ![file exists $dev_xdc] } { error "\[DFX\] no floorplan $dev_xdc" }
    }
    if { [file exists $dev_xdc] } { set pblock_xdc $dev_xdc }
}
add_files -fileset constrs_1 -norecurse $pblock_xdc
puts "\[DFX\] floorplan $pblock_xdc"

puts "\[DFX\] RP $rp_cell, RMs $rm_list + greybox"
puts "\[DFX\] synthesis runs: synth_1 $::dfx_rm_synth_runs"
puts "\[DFX\] implementation runs: impl_1 (rm_${rm_first}) $::dfx_child_runs"
