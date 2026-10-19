// FPGA replacement for Ibex's prim_generic_clock_gating.sv (a latch and an AND
// on the core clock, which stops the clock in WFI sleep only to save power).
// In fabric that gated clock is skewed against the rest of the SoC: the Nexys
// A7-100T DFX build failed hold by 0.1 ns on MBUS -> load-store unit (1.7 ns
// of clock skew). A plain pass-through, as for the CV32E40P (step 0); the
// controller still idles the pipeline in sleep.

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
