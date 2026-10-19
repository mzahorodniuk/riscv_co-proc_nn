# Description: Real area of an HLS network RM's core (nn_top), without the whole
#              DFX build: Vivado out-of-context synthesis of rm_<rm>/hls/*.v, or
#              of a FINN RM's rm_<rm>/finn/*.sv with nn_finn/nn_top.sv (step 18).
#              The HLS estimates (csynth.rpt) were more than twice Vivado's LUT
#              count for RM H, so size the Pblock from this instead.
#
#              The feature unit too (step 15 stage 2): <rm> = feat is the HLS
#              kernel feat_hls/feat_top*.v with its wrapper nn_feat_hls.sv, feat_rtl
#              the hand-written nn_ae/nn_feat.sv; both are module nn_feat (top
#              feat_top for the kernel alone).
#
#   vivado -mode batch -nojournal -nolog -source ooc_area.tcl -tclargs <rm> <out dir> [<top>]
#
# <top> defaults to nn_top, or nn_feat for feat and feat_rtl.
# Writes <out dir>/util.rpt and util_h.rpt (per module).

set rm      [lindex $argv 0]
set out     [file normalize [lindex $argv 1]]
set coproc  [file normalize [file dirname [info script]]/../rtl/coproc]
set rtl_dir $coproc/rm_${rm}/hls
if { [llength $argv] > 2 } {
    set top [lindex $argv 2]
} elseif { $rm == "feat" || $rm == "feat_rtl" } {
    set top nn_feat
} else {
    set top nn_top
}

file mkdir $out
set rm_dir [file dirname $rtl_dir]
if { $rm == "feat" } {
    read_verilog [lsort [glob $coproc/feat_hls/*.v]]
    read_verilog -sv $coproc/feat_hls/nn_feat_hls.sv
} elseif { $rm == "feat_rtl" } {
    read_verilog -sv $coproc/nn_ae/nn_feat.sv
} elseif { [file isdirectory $rm_dir/finn] } {
    # FINN RM (step 18): the FINN design and its stream adapter, also named nn_top
    read_verilog -sv [list $rm_dir/nn_weights_pkg.sv {*}[glob $rm_dir/finn/*.sv] \
                          [file dirname $rm_dir]/nn_finn/nn_top.sv]
} else {
    # $readmemh paths in the HLS ROMs are relative ("./<rom>.dat")
    cd $rtl_dir
    read_verilog [glob *.v]
}
synth_design -top $top -part xc7a100tcsg324-1 -mode out_of_context -flatten_hierarchy rebuilt
report_utilization -file $out/util.rpt
report_utilization -hierarchical -hierarchical_depth 2 -file $out/util_h.rpt
