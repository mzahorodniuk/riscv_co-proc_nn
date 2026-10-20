# Description: Vitis HLS synthesis of the feature-extraction kernel feat_top()
#              (step 15 stage 2) into Verilog. Run by sw/host/nn_hls_export.py
#              --feat from hw/xilinx/hls/build/feat, or by hand:
#
#                [FEAT_FVECTORS=<fvectors file>] vitis_hls -f feat_top.tcl
#
#              C simulation checks every raw window of the file (default
#              hw/sim/coproc_rm/fvectors_q.txt) against the Python reference's
#              features first; the RTL lands in feat_top_prj/solution1/syn/verilog.
#
#              Settings as nn_top.tcl: Nexys A7-100T part, 50 MHz, active-low reset
#              (the RP's rst_ni).

set hls_dir [file dirname [file normalize [info script]]]
if { [info exists ::env(FEAT_FVECTORS)] } {
    set fvec [file normalize $::env(FEAT_FVECTORS)]
} else {
    set fvec [file normalize $hls_dir/../../../sim/coproc_rm/fvectors_q.txt]
}
set cflags "-std=c++14 -I$hls_dir"

open_project -reset feat_top_prj
set_top feat_top
add_files $hls_dir/feat_top.cpp -cflags $cflags
add_files -tb $hls_dir/feat_top_tb.cpp -cflags $cflags

open_solution -reset solution1 -flow_target vivado
set_part xc7a100tcsg324-1
create_clock -period 20 -name default
set_clock_uncertainty 27% default
config_compile -name_max_length 80
config_rtl -reset control -reset_level low

csim_design -argv "$fvec"
csynth_design
exit
