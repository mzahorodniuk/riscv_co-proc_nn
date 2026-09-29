// Description: NNCTL, the NN co-processor's bus front-end: an AXI4 slave that
//              turns loads and stores into co-processor requests, so any core
//              on MBUS can use the co-processor, not only the CV32E40P through
//              its APU port. The requests go through nn_coproc_arb to the same
//              shim, so they get the same answers (errors included) and the
//              same bounded latency.
//
//              Register map (32-bit words, offsets in the 4 KiB range):
//                0x000       RW  ARG_A
//                0x004       RW  ARG_B
//                0x008       R   RESULT of the last op issued by a write
//                0x00C       R   STATUS {NNCTL_MAGIC, 15'b0, RESULT is an error}
//                0x100+4*op  R   issue op(ARG_A, ARG_B); the read data is the result
//                0x200+4*op  W   issue op(ARG_A, wdata); the write response is
//                                sent once the op is answered; result in RESULT
//              Other offsets read as 0 and ignore writes. One transaction is
//              served at a time; bursts are split into single-word accesses
//              (INCR and WRAP both increment, FIXED keeps the address).
//
//              NNCTL is reset with the bus, the co-processor with the core
//              (cp_rst_ni). While the co-processor is in reset, ops are answered
//              NN_ERR_DECOUPLED here, and one in flight is abandoned the same
//              way, so no bus transaction is ever left without a response.

module nn_coproc_axi
  import nn_coproc_pkg::*;
#(
    parameter int unsigned ID_W   = 5,
    parameter int unsigned ADDR_W = 12
) (
    input  logic clk_i,
    input  logic rst_ni,
    input  logic cp_rst_ni,  // co-processor (arbiter, shim) out of reset

    // AXI4 slave (MBUS_to_NNCTL_0)
    input  logic [  ID_W-1:0] s_axi_awid,
    input  logic [ADDR_W-1:0] s_axi_awaddr,
    input  logic [       7:0] s_axi_awlen,
    input  logic [       1:0] s_axi_awburst,
    input  logic              s_axi_awvalid,
    output logic              s_axi_awready,
    input  logic [      31:0] s_axi_wdata,
    input  logic [       3:0] s_axi_wstrb,
    input  logic              s_axi_wvalid,
    output logic              s_axi_wready,
    output logic [  ID_W-1:0] s_axi_bid,
    output logic [       1:0] s_axi_bresp,
    output logic              s_axi_bvalid,
    input  logic              s_axi_bready,
    input  logic [  ID_W-1:0] s_axi_arid,
    input  logic [ADDR_W-1:0] s_axi_araddr,
    input  logic [       7:0] s_axi_arlen,
    input  logic [       1:0] s_axi_arburst,
    input  logic              s_axi_arvalid,
    output logic              s_axi_arready,
    output logic [  ID_W-1:0] s_axi_rid,
    output logic [      31:0] s_axi_rdata,
    output logic [       1:0] s_axi_rresp,
    output logic              s_axi_rlast,
    output logic              s_axi_rvalid,
    input  logic              s_axi_rready,

    // Co-processor request port (APU handshake, to nn_coproc_arb)
    output logic        req_o,
    input  logic        gnt_i,
    output logic [ 5:0] op_o,
    output logic [31:0] a_o,
    output logic [31:0] b_o,
    input  logic        rvalid_i,
    input  logic [31:0] result_i
);

  localparam logic [15:0] NNCTL_MAGIC = 16'h4E43;  // "NC"

  localparam logic [ADDR_W-1:0] OFF_ARG_A  = 'h000;
  localparam logic [ADDR_W-1:0] OFF_ARG_B  = 'h004;
  localparam logic [ADDR_W-1:0] OFF_RESULT = 'h008;
  localparam logic [ADDR_W-1:0] OFF_STATUS = 'h00C;

  typedef enum logic [2:0] {
    IDLE,
    R_ACCESS,  // decode one read beat
    R_OP,      // read-issued op: request / wait for the answer
    R_RESP,    // read data beat
    W_DATA,    // wait for one write beat
    W_OP,      // write-issued op: request / wait for the answer
    B_RESP     // write response
  } state_e;

  state_e            state_q;
  logic [  ID_W-1:0] id_q;
  logic [ADDR_W-1:0] addr_q;
  logic [       7:0] len_q, beat_q;
  logic [       1:0] burst_q;
  logic [      31:0] arg_a_q, arg_b_q, result_q, rdata_q, wdata_q;
  logic              req_q;  // request raised, not yet granted
  logic              wait_q; // granted, answer pending

  logic [ADDR_W-1:0] next_addr;
  assign next_addr = (burst_q == 2'b00) ? addr_q : addr_q + ADDR_W'(4);

  // Op address windows
  logic is_rop, is_wop;
  assign is_rop = (addr_q[ADDR_W-1:8] == (ADDR_W - 8)'(1));
  assign is_wop = (addr_q[ADDR_W-1:8] == (ADDR_W - 8)'(2));

  function automatic logic [31:0] merge(input logic [31:0] old, input logic [31:0] d,
                                        input logic [3:0] strb);
    for (int i = 0; i < 4; i++) if (strb[i]) old[8*i+:8] = d[8*i+:8];
    return old;
  endfunction

  assign s_axi_arready = (state_q == IDLE);
  assign s_axi_awready = (state_q == IDLE) && !s_axi_arvalid;
  assign s_axi_wready  = (state_q == W_DATA);

  assign s_axi_rid    = id_q;
  assign s_axi_rdata  = rdata_q;
  assign s_axi_rresp  = 2'b00;
  assign s_axi_rlast  = (beat_q == len_q);
  assign s_axi_rvalid = (state_q == R_RESP);

  assign s_axi_bid    = id_q;
  assign s_axi_bresp  = 2'b00;
  assign s_axi_bvalid = (state_q == B_RESP);

  assign req_o = req_q;
  assign op_o  = addr_q[7:2];
  assign a_o   = arg_a_q;
  assign b_o   = (state_q == W_OP) ? wdata_q : arg_b_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q  <= IDLE;
      id_q     <= '0;
      addr_q   <= '0;
      len_q    <= '0;
      beat_q   <= '0;
      burst_q  <= 2'b01;
      arg_a_q  <= '0;
      arg_b_q  <= '0;
      result_q <= '0;
      rdata_q  <= '0;
      wdata_q  <= '0;
      req_q    <= 1'b0;
      wait_q   <= 1'b0;
    end else begin
      unique case (state_q)
        IDLE: begin
          beat_q <= '0;
          if (s_axi_arvalid) begin
            id_q    <= s_axi_arid;
            addr_q  <= {s_axi_araddr[ADDR_W-1:2], 2'b00};
            len_q   <= s_axi_arlen;
            burst_q <= s_axi_arburst;
            state_q <= R_ACCESS;
          end else if (s_axi_awvalid) begin
            id_q    <= s_axi_awid;
            addr_q  <= {s_axi_awaddr[ADDR_W-1:2], 2'b00};
            len_q   <= s_axi_awlen;
            burst_q <= s_axi_awburst;
            state_q <= W_DATA;
          end
        end

        R_ACCESS: begin
          if (is_rop && !cp_rst_ni) begin
            rdata_q <= NN_ERR_DECOUPLED;
            state_q <= R_RESP;
          end else if (is_rop) begin
            req_q   <= 1'b1;
            state_q <= R_OP;
          end else begin
            unique case (addr_q)
              OFF_ARG_A:  rdata_q <= arg_a_q;
              OFF_ARG_B:  rdata_q <= arg_b_q;
              OFF_RESULT: rdata_q <= result_q;
              OFF_STATUS: rdata_q <= {NNCTL_MAGIC, 15'b0, result_q[31]};
              default:    rdata_q <= '0;
            endcase
            state_q <= R_RESP;
          end
        end

        R_OP: begin
          if (!cp_rst_ni) begin
            req_q   <= 1'b0;
            wait_q  <= 1'b0;
            rdata_q <= NN_ERR_DECOUPLED;
            state_q <= R_RESP;
          end else begin
            if (req_q && gnt_i) begin
              req_q  <= 1'b0;
              wait_q <= 1'b1;
            end
            if (wait_q && rvalid_i) begin
              wait_q  <= 1'b0;
              rdata_q <= result_i;
              state_q <= R_RESP;
            end
          end
        end

        R_RESP: begin
          if (s_axi_rready) begin
            if (beat_q == len_q) state_q <= IDLE;
            else begin
              beat_q  <= beat_q + 1'b1;
              addr_q  <= next_addr;
              state_q <= R_ACCESS;
            end
          end
        end

        W_DATA: begin
          if (s_axi_wvalid) begin
            wdata_q <= s_axi_wdata;
            if (is_wop) begin
              req_q   <= 1'b1;
              state_q <= W_OP;
            end else begin
              if (addr_q == OFF_ARG_A) arg_a_q <= merge(arg_a_q, s_axi_wdata, s_axi_wstrb);
              if (addr_q == OFF_ARG_B) arg_b_q <= merge(arg_b_q, s_axi_wdata, s_axi_wstrb);
              if (beat_q == len_q) state_q <= B_RESP;
              else begin
                beat_q <= beat_q + 1'b1;
                addr_q <= next_addr;
              end
            end
          end
        end

        W_OP: begin
          if (req_q && gnt_i && cp_rst_ni) begin
            req_q  <= 1'b0;
            wait_q <= 1'b1;
          end
          if (!cp_rst_ni || (wait_q && rvalid_i)) begin
            req_q    <= 1'b0;
            wait_q   <= 1'b0;
            result_q <= cp_rst_ni ? result_i : NN_ERR_DECOUPLED;
            if (beat_q == len_q) state_q <= B_RESP;
            else begin
              beat_q  <= beat_q + 1'b1;
              addr_q  <= next_addr;
              state_q <= W_DATA;
            end
          end
        end

        B_RESP: begin
          if (s_axi_bready) state_q <= IDLE;
        end

        default: state_q <= IDLE;
      endcase
    end
  end

endmodule
