// Description: Port-only Xilinx primitives for `make lint` (Verilator cannot
//              elaborate the unisim models, which reference glbl).
/* verilator lint_off UNUSEDSIGNAL */
/* verilator lint_off UNUSEDPARAM */
/* verilator lint_off UNDRIVEN */
module MMCME2_BASE #(
    parameter real CLKIN1_PERIOD = 0.0, parameter real CLKFBOUT_MULT_F = 5.0,
    parameter int DIVCLK_DIVIDE = 1, parameter real CLKOUT0_DIVIDE_F = 1.0,
    parameter int CLKOUT1_DIVIDE = 1, parameter int CLKOUT2_DIVIDE = 1,
    parameter real CLKOUT1_PHASE = 0.0, parameter real CLKOUT2_PHASE = 0.0
) (
    input  wire CLKIN1, CLKFBIN, PWRDWN, RST,
    output wire CLKFBOUT, CLKFBOUTB, CLKOUT0, CLKOUT0B, CLKOUT1, CLKOUT1B,
                CLKOUT2, CLKOUT2B, CLKOUT3, CLKOUT3B, CLKOUT4, CLKOUT5, CLKOUT6, LOCKED
);
endmodule
module BUFG (input wire I, output wire O); assign O = I; endmodule
module ODDR #(parameter DDR_CLK_EDGE = "", parameter SRTYPE = "")
    (input wire C, CE, D1, D2, R, S, output wire Q);
endmodule
module FDPE #(parameter INIT = 1'b1) (input wire C, CE, D, PRE, output wire Q); endmodule
module IOBUF (input wire I, T, output wire O, inout wire IO); endmodule
/* verilator lint_on UNDRIVEN */
/* verilator lint_on UNUSEDPARAM */
/* verilator lint_on UNUSEDSIGNAL */
