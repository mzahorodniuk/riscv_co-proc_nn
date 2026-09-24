// Description: NNMEM storage: true dual-port RAM with byte write enables and
//              one-cycle read latency on both ports, one clock. Port A is the
//              CPU's (axi_bram_ctrl), port B the NN co-processor's. Written in
//              the UG901 inference style so that Vivado maps it to block RAM
//              and the simulation runs the same code. Same-address write/read
//              across ports: the read returns the old data (read-first).

module nn_mem_tdp #(
    parameter int unsigned DEPTH = 8192,  // 32-bit words
    localparam int unsigned AW = $clog2(DEPTH)
) (
    input  logic          clk_i,

    input  logic          a_en_i,
    input  logic [   3:0] a_we_i,
    input  logic [AW-1:0] a_addr_i,
    input  logic [  31:0] a_wdata_i,
    output logic [  31:0] a_rdata_o,

    input  logic          b_en_i,
    input  logic [   3:0] b_we_i,
    input  logic [AW-1:0] b_addr_i,
    input  logic [  31:0] b_wdata_i,
    output logic [  31:0] b_rdata_o
);

  (* ram_style = "block" *) logic [31:0] mem[DEPTH];

  always_ff @(posedge clk_i) begin
    if (a_en_i) begin
      a_rdata_o <= mem[a_addr_i];
      for (int i = 0; i < 4; i++) if (a_we_i[i]) mem[a_addr_i][8*i+:8] <= a_wdata_i[8*i+:8];
    end
  end

  always_ff @(posedge clk_i) begin
    if (b_en_i) begin
      b_rdata_o <= mem[b_addr_i];
      for (int i = 0; i < 4; i++) if (b_we_i[i]) mem[b_addr_i][8*i+:8] <= b_wdata_i[8*i+:8];
    end
  end

endmodule
