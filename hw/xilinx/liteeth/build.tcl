# Description: Non-project build of the LiteEth Etherbone bring-up.
#   vivado -mode batch -source build.tcl -tclargs <root> <out dir> <eth phase deg>

set root   [lindex $argv 0]
set out    [lindex $argv 1]
set phase  [lindex $argv 2]
set part   xc7a100tcsg324-1
set here   $root/hw/xilinx/liteeth

file mkdir $out
read_verilog $here/gen/liteeth_core.v
read_verilog -sv [list $here/eth_bringup_regs.sv $here/eth_bringup_top.sv]
read_xdc $here/eth_bringup.xdc

synth_design -top eth_bringup_top -part $part -generic ETH_PHASE=$phase
opt_design
place_design
phys_opt_design
route_design
report_timing_summary -file $out/timing.rpt
report_utilization    -file $out/utilization.rpt
report_utilization -hierarchical -file $out/utilization_hier.rpt
report_io             -file $out/io.rpt
write_bitstream -force $out/eth_bringup.bit
