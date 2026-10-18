# Description: Real area of an HLS network RM's core (nn_top), without the whole
#              DFX build: Vivado out-of-context synthesis of rm_<rm>/hls/*.v, or
#              of a FINN RM's rm_<rm>/finn/*.sv with nn_finn/nn_top.sv (step 18).
#              The HLS estimates (csynth.rpt) were more than twice Vivado's LUT
#              count for RM H, so size the Pblock from this instead.
#
#   vivado -mode batch -nojournal -nolog -source ooc_area.tcl -tclargs <rm> <out dir>
#
# Writes <out dir>/util.rpt and util_h.rpt (per module).

set rm      [lindex $argv 0]
set out     [file normalize [lindex $argv 1]]
set rtl_dir [file normalize [file dirname [info script]]/../rtl/coproc/rm_${rm}/hls]

file mkdir $out
set rm_dir [file dirname $rtl_dir]
if { [file isdirectory $rm_dir/finn] } {
    # FINN RM (step 18): the FINN design and its stream adapter, also named nn_top
    read_verilog -sv [list $rm_dir/nn_weights_pkg.sv {*}[glob $rm_dir/finn/*.sv] \
                          [file dirname $rm_dir]/nn_finn/nn_top.sv]
} else {
    # $readmemh paths in the HLS ROMs are relative ("./<rom>.dat")
    cd $rtl_dir
    read_verilog [glob *.v]
}
synth_design -top nn_top -part xc7a100tcsg324-1 -mode out_of_context -flatten_hierarchy rebuilt
report_utilization -file $out/util.rpt
report_utilization -hierarchical -hierarchical_depth 2 -file $out/util_h.rpt
