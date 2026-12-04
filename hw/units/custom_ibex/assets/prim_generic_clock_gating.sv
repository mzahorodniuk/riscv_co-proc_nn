// FPGA replacement for Ibex's prim_generic_clock_gating.sv: a plain pass-through.

module prim_generic_clock_gating #(
  parameter bit NoFpgaGate = 1'b0,  // no function here, as in the generic gate
  parameter bit FpgaBufGlobal = 1'b1
) (
  input        clk_i,
  input        en_i,
  input        test_en_i,
  output logic clk_o
);

  assign clk_o = clk_i;

endmodule
