# Description: Fmax probe of the main clock domain (MBUS) at 50 MHz: the 20 MHz
#              clock (50 ns) keeps its period and 30 ns of setup uncertainty leave
#              20 ns for every path inside the domain. The bitstream still runs at
#              20 MHz.
# Use: XDC_EXTRA=$XILINX_ROOT/synth/constraints/fmax_mbus_50mhz.xdc (build_bitstream.tcl)

set_clock_uncertainty -setup 30.000 -from [get_clocks clk_20_xlnx_clk_wiz] -to [get_clocks clk_20_xlnx_clk_wiz]
