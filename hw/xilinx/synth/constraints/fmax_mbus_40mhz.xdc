# Description: Fmax probe of the main clock domain (MBUS). The clock wizard has
#              no 40 MHz output, so the 20 MHz clock (50 ns) keeps its period and
#              25 ns of setup uncertainty leaves 25 ns for every path inside the
#              domain: the 40 MHz budget. The bitstream still runs at 20 MHz.
#              Hold and the paths to and from other clocks are untouched.
# Use: XDC_EXTRA=$XILINX_ROOT/synth/constraints/fmax_mbus_40mhz.xdc (build_bitstream.tcl)

set_clock_uncertainty -setup 25.000 -from [get_clocks clk_20_xlnx_clk_wiz] -to [get_clocks clk_20_xlnx_clk_wiz]
