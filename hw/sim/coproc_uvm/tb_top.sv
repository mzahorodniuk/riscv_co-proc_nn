// Description: Top of the UVM bench: clock, reset, nn_coproc_top with one RM,
//              an NNMEM port B model and the APU interface; run_test() starts
//              the test named by +UVM_TESTNAME.

module tb_top;

  import uvm_pkg::*;
  import nn_coproc_pkg::*;
  import nn_uvm_pkg::*;

  logic clk = 1'b0;
  always #5 clk = ~clk;

  nn_apu_if apu_if (.clk(clk));

  // Reset is released away from the rising edge: on the edge itself the flops
  // and the driver race, and the first request can fall in the cycles after reset
  // where the shim still reports decoupled / no RM
  initial begin
    apu_if.rst_n    = 1'b0;
    apu_if.decouple = 1'b0;
    repeat (5) @(negedge clk);
    apu_if.rst_n = 1'b1;
  end

  logic                 nm_en;
  logic [          3:0] nm_we;
  logic [NN_MEM_AW-1:0] nm_addr;
  logic [         31:0] nm_wdata, nm_rdata;

  nn_coproc_top dut (
      .clk_i       (clk),
      .rst_ni      (apu_if.rst_n),
      .apu_req_i   (apu_if.req),
      .apu_gnt_o   (apu_if.gnt),
      .apu_op_i    (apu_if.op),
      .apu_a_i     (apu_if.a),
      .apu_b_i     (apu_if.b),
      .apu_rvalid_o(apu_if.rvalid),
      .apu_result_o(apu_if.result),
      .decouple_i  (apu_if.decouple),
      .mem_en_o    (nm_en),
      .mem_we_o    (nm_we),
      .mem_addr_o  (nm_addr),
      .mem_wdata_o (nm_wdata),
      .mem_rdata_i (nm_rdata),
      .spare_i     ('0),
      .irq_o       (),
      .decoupled_o ()
  );

  // NNMEM port B model: one-cycle synchronous BRAM
  logic [31:0] nnmem[2**NN_MEM_AW];
  always_ff @(posedge clk) begin
    if (nm_en) begin
      for (int i = 0; i < 4; i++) if (nm_we[i]) nnmem[nm_addr][8*i+:8] <= nm_wdata[8*i+:8];
      nm_rdata <= nnmem[nm_addr];
    end
  end

  initial begin
    uvm_config_db#(virtual nn_apu_if)::set(null, "uvm_test_top.*", "vif", apu_if);
    run_test();
  end

endmodule
