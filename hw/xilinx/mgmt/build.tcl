# Description: Non-project build of the management bring-up design.
#   vivado -mode batch -source build.tcl -tclargs <root> <fw hex> <out dir>

set root   [lindex $argv 0]
set fw     [lindex $argv 1]
set out    [lindex $argv 2]
set part   xc7a100tcsg324-1

file mkdir $out
read_verilog $root/hw/units/custom_picorv32/rtl/picorv32.v
read_verilog -sv [list \
    $root/hw/xilinx/rtl/mgmt/mgmt_spi.sv \
    $root/hw/xilinx/rtl/mgmt/mgmt_uart.sv \
    $root/hw/xilinx/rtl/mgmt/mgmt_axi.sv \
    $root/hw/xilinx/rtl/mgmt/mgmt_top.sv \
    $root/hw/xilinx/mgmt/mgmt_bringup_top.sv ]
read_xdc $root/hw/xilinx/mgmt/mgmt_bringup.xdc

synth_design -top mgmt_bringup_top -part $part -generic FW_HEX=$fw
opt_design
place_design
phys_opt_design
route_design
report_timing_summary -file $out/timing.rpt
report_utilization    -file $out/utilization.rpt
report_io             -file $out/io.rpt
write_bitstream -force $out/mgmt_bringup.bit
