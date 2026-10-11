# Description: Vitis HLS synthesis of nn_top() (nn_top.cpp + the hls4ml network
#              nnh.cpp) into Verilog for an hls4ml network RM (step 15). Run by
#              sw/host/nn_hls_export.py --synth from the build directory:
#
#                NNH_FW=<firmware dir> NNH_FEATS=<features> NNH_EXPECTED=<expected> \
#                vitis_hls -f nn_top.tcl
#
#              C simulation checks the g++ results (expected) first; the RTL lands
#              in nn_top_prj/solution1/syn/verilog.
#
#              Settings follow hls4ml's own build_prj.tcl for the Vitis backend,
#              with an active-low reset (the RP's rst_ni) and the Nexys A7-100T part.

set hls_dir  [file dirname [file normalize [info script]]]
set fw       [file normalize $::env(NNH_FW)]
set feats    [file normalize $::env(NNH_FEATS)]
set expected [file normalize $::env(NNH_EXPECTED)]
set cflags   "-std=c++14 -I$hls_dir -I$fw"

open_project -reset nn_top_prj
set_top nn_top
add_files $hls_dir/nn_top.cpp -cflags $cflags
add_files $fw/nnh.cpp -cflags $cflags
add_files -tb $hls_dir/nn_top_tb.cpp -cflags $cflags
add_files -tb $fw/weights  ;# csim loads the weights from ./weights

open_solution -reset solution1 -flow_target vivado
set_part xc7a100tcsg324-1
create_clock -period 20 -name default
set_clock_uncertainty 27% default
config_compile -name_max_length 80
config_schedule -enable_dsp_full_reg=false
config_rtl -reset control -reset_level low

csim_design -argv "$feats csim_out.txt $expected"
csynth_design
exit
