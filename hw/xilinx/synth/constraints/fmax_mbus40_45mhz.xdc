# Description: Fmax probe of the main clock domain (MBUS) at 45 MHz on the 40 MHz
#              build (MBUS_40): the 40 MHz clock (25 ns) keeps its period and
#              2.778 ns of setup uncertainty leave 22.222 ns for every path inside
#              the domain. The bitstream still runs at 40 MHz.
# Use: XDC_EXTRA=$XILINX_ROOT/synth/constraints/fmax_mbus40_45mhz.xdc (build_bitstream.tcl)

set_clock_uncertainty -setup 2.778 -from [get_clocks clk_40_xlnx_clk_wiz] -to [get_clocks clk_40_xlnx_clk_wiz]
