// Description: Lets two requesters share the NN co-processor's shim: the core's
//              APU port (port 0) and the NNCTL bus front-end (port 1), so a core
//              without the APU patch can use the co-processor over AXI. Both
//              ports have the APU handshake (req held until gnt; exactly one
//              rvalid per accepted request). One request is in flight at a time,
//              as the shim requires; when both ask, the one not served last
//              goes first. A requester waits (gnt low) at most for the other's
//              request, which the shim's timeout bounds.

module nn_coproc_arb (
    input  logic clk_i,
    input  logic rst_ni,

    // Port 0: core APU
    input  logic        p0_req_i,
    output logic        p0_gnt_o,
    input  logic [ 5:0] p0_op_i,
    input  logic [31:0] p0_a_i,
    input  logic [31:0] p0_b_i,
    output logic        p0_rvalid_o,

    // Port 1: bus front-end (nn_coproc_axi)
    input  logic        p1_req_i,
    output logic        p1_gnt_o,
    input  logic [ 5:0] p1_op_i,
    input  logic [31:0] p1_a_i,
    input  logic [31:0] p1_b_i,
    output logic        p1_rvalid_o,

    // Result of the answered request (both ports)
    output logic [31:0] result_o,

    // Shim (nn_coproc_top apu_*)
    output logic        req_o,
    input  logic        gnt_i,
    output logic [ 5:0] op_o,
    output logic [31:0] a_o,
    output logic [31:0] b_o,
    input  logic        rvalid_i,
    input  logic [31:0] result_i
);

  logic inflight_q, owner_q, last_q;
  logic free, sel1;

  // A new request may go out in the cycle the previous one is answered
  assign free = !inflight_q || rvalid_i;
  assign sel1 = p1_req_i && (!p0_req_i || !last_q);

  assign req_o = free && (p0_req_i || p1_req_i);
  assign op_o  = sel1 ? p1_op_i : p0_op_i;
  assign a_o   = sel1 ? p1_a_i : p0_a_i;
  assign b_o   = sel1 ? p1_b_i : p0_b_i;

  assign p0_gnt_o = free && !sel1 && gnt_i;
  assign p1_gnt_o = free && sel1 && gnt_i;

  assign p0_rvalid_o = rvalid_i && inflight_q && !owner_q;
  assign p1_rvalid_o = rvalid_i && inflight_q && owner_q;
  assign result_o    = result_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      inflight_q <= 1'b0;
      owner_q    <= 1'b0;
      last_q     <= 1'b0;
    end else begin
      if (req_o && gnt_i) begin
        inflight_q <= 1'b1;
        owner_q    <= sel1;
        last_q     <= sel1;
      end else if (rvalid_i) begin
        inflight_q <= 1'b0;
      end
    end
  end

endmodule
