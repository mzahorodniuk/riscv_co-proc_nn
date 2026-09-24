// Description: Static side of the NN co-processor. It sits between the core's
//              APU port and the Reconfigurable Partition (nn_rp) and makes sure
//              that every accepted request gets exactly one answer, whatever the
//              RP does:
//              - INFO 0 is answered here (shim magic, version, status);
//              - while decoupled, or with no RM present, requests get an error;
//              - an RM that does not answer within TIMEOUT_CYCLES gets an error
//                and is held in reset for RESET_CYCLES.
//              Both directions of the RP boundary are registered here, and the
//              RP's outputs are ignored or forced inactive while decoupled.
//
//              RP memory port timing (seen from nn_rp): read data for an
//              en & !we request arrives on mem_rdata_i NN_MEM_RD_LAT cycles later.

module nn_coproc_top
  import nn_coproc_pkg::*;
#(
    parameter int unsigned TIMEOUT_CYCLES = 4096,
    parameter int unsigned RESET_CYCLES   = 16
) (
    input  logic clk_i,
    input  logic rst_ni,

    // Core APU port (cv32e40p_top coproc_*)
    input  logic        apu_req_i,
    output logic        apu_gnt_o,
    input  logic [ 5:0] apu_op_i,
    input  logic [31:0] apu_a_i,
    input  logic [31:0] apu_b_i,
    output logic        apu_rvalid_o,
    output logic [31:0] apu_result_o,

    // Decouple request (reconfiguration in progress)
    input  logic decouple_i,

    // Shared memory, port B (NNMEM)
    output logic                 mem_en_o,
    output logic [          3:0] mem_we_o,
    output logic [NN_MEM_AW-1:0] mem_addr_o,
    output logic [         31:0] mem_wdata_o,
    input  logic [         31:0] mem_rdata_i,

    // Reserved static <-> RP signals
    input  logic [NN_SPARE_W-1:0] spare_i,
    output logic                  irq_o,
    output logic                  decoupled_o
);

  //////////////////////////////
  // Reconfigurable Partition //
  //////////////////////////////

  logic                  rp_rst_n;
  logic                  rp_cmd_valid;
  logic [           5:0] rp_cmd_op;
  logic [          31:0] rp_cmd_a;
  logic [          31:0] rp_cmd_b;
  logic                  rp_rsp_valid;
  logic [          31:0] rp_rsp_data;
  logic                  rp_mem_en;
  logic [           3:0] rp_mem_we;
  logic [ NN_MEM_AW-1:0] rp_mem_addr;
  logic [          31:0] rp_mem_wdata;
  logic [          31:0] rp_mem_rdata;
  logic [NN_SPARE_W-1:0] rp_spare_in;
  logic [NN_SPARE_W-1:0] rp_spare_out;
  logic                  rp_irq;

  nn_rp nn_rp_u (
      .clk_i        (clk_i),
      .rst_ni       (rp_rst_n),
      .cmd_valid_i  (rp_cmd_valid),
      .cmd_op_i     (rp_cmd_op),
      .cmd_a_i      (rp_cmd_a),
      .cmd_b_i      (rp_cmd_b),
      .rsp_valid_o  (rp_rsp_valid),
      .rsp_data_o   (rp_rsp_data),
      .mem_en_o     (rp_mem_en),
      .mem_we_o     (rp_mem_we),
      .mem_addr_o   (rp_mem_addr),
      .mem_wdata_o  (rp_mem_wdata),
      .mem_rdata_i  (rp_mem_rdata),
      .spare_i      (rp_spare_in),
      .spare_o      (rp_spare_out),
      .irq_o        (rp_irq)
  );

  /////////////////////////////////////
  // Registered boundary, decoupling //
  /////////////////////////////////////

  logic                  decouple_q;
  logic                  rsp_valid_q;
  logic [          31:0] rsp_data_q;
  logic [NN_SPARE_W-1:0] spare_out_q;
  logic                  irq_q;
  logic                  rm_present;

  typedef enum logic [1:0] {
    IDLE,
    BUSY,
    RESET
  } state_e;

  state_e state_q, state_d;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      decouple_q   <= 1'b1;
      rsp_valid_q  <= 1'b0;
      rsp_data_q   <= '0;
      spare_out_q  <= '0;
      irq_q        <= 1'b0;
      rp_rst_n     <= 1'b0;
      rp_mem_rdata <= '0;
      rp_spare_in  <= '0;
      mem_en_o     <= 1'b0;
      mem_we_o     <= '0;
      mem_addr_o   <= '0;
      mem_wdata_o  <= '0;
    end else begin
      decouple_q   <= decouple_i;
      // RP outputs are only trusted while coupled
      rsp_valid_q  <= rp_rsp_valid & ~decouple_q;
      rsp_data_q   <= rp_rsp_data;
      spare_out_q  <= decouple_q ? '0 : rp_spare_out;
      irq_q        <= rp_irq & ~decouple_q;
      rp_rst_n     <= ~decouple_q & (state_d != RESET);
      rp_mem_rdata <= mem_rdata_i;
      rp_spare_in  <= spare_i;
      mem_en_o     <= rp_mem_en & ~decouple_q;
      mem_we_o     <= decouple_q ? '0 : rp_mem_we;
      mem_addr_o   <= rp_mem_addr;
      mem_wdata_o  <= rp_mem_wdata;
    end
  end

  assign rm_present  = spare_out_q[NN_SPARE_RM_PRESENT];
  assign irq_o       = irq_q;
  assign decoupled_o = decouple_q;

  ///////////////////////////////
  // Request / response engine //
  ///////////////////////////////

  localparam int unsigned CNT_W = $clog2(TIMEOUT_CYCLES + 1) > $clog2(RESET_CYCLES + 1) ?
                                  $clog2(TIMEOUT_CYCLES + 1) : $clog2(RESET_CYCLES + 1);

  logic [CNT_W-1:0] cnt_q, cnt_d;
  logic             rvalid_d;
  logic [     31:0] result_d;
  logic             cmd_valid_d;
  logic [     31:0] shim_info;

  assign shim_info = {NN_SHIM_MAGIC, NN_SHIM_VERSION, 6'b0, rm_present, decouple_q};

  // Requests are always granted, except in the RESET_CYCLES after a timeout or
  // decouple, where the core waits for a bounded time. While decoupled (which
  // can last for a whole reconfiguration) every request is answered at once, so
  // the pipeline and the debugger never wait on the RP.
  assign apu_gnt_o = !(state_q == RESET && !decouple_q);

  always_comb begin
    state_d     = state_q;
    cnt_d       = cnt_q;
    rvalid_d    = 1'b0;
    result_d    = '0;
    cmd_valid_d = 1'b0;

    unique case (state_q)
      IDLE: begin
        if (decouple_q) begin
          // Leave through RESET once coupled again, so the RM starts clean
          if (apu_req_i) begin
            rvalid_d = 1'b1;
            result_d = (apu_op_i == NN_OP_INFO && apu_a_i == NN_INFO_SHIM) ? shim_info :
                                                                             NN_ERR_DECOUPLED;
          end
          state_d = RESET;
          cnt_d   = '0;
        end else if (apu_req_i) begin
          if (apu_op_i == NN_OP_INFO && apu_a_i == NN_INFO_SHIM) begin
            rvalid_d = 1'b1;
            result_d = shim_info;
          end else if (!rm_present) begin
            rvalid_d = 1'b1;
            result_d = NN_ERR_NO_RM;
          end else begin
            cmd_valid_d = 1'b1;
            state_d     = BUSY;
            cnt_d       = '0;
          end
        end
      end

      BUSY: begin
        cnt_d = cnt_q + 1'b1;
        if (decouple_q) begin
          rvalid_d = 1'b1;
          result_d = NN_ERR_DECOUPLED;
          state_d  = RESET;
          cnt_d    = '0;
        end else if (rsp_valid_q) begin
          rvalid_d = 1'b1;
          result_d = rsp_data_q;
          state_d  = IDLE;
        end else if (cnt_q == CNT_W'(TIMEOUT_CYCLES)) begin
          rvalid_d = 1'b1;
          result_d = NN_ERR_TIMEOUT;
          state_d  = RESET;
          cnt_d    = '0;
        end
      end

      RESET: begin
        // Hold the RP in reset; stay here while decoupled
        if (decouple_q) begin
          cnt_d = '0;
          if (apu_req_i) begin
            rvalid_d = 1'b1;
            result_d = (apu_op_i == NN_OP_INFO && apu_a_i == NN_INFO_SHIM) ? shim_info :
                                                                             NN_ERR_DECOUPLED;
          end
        end else if (cnt_q == CNT_W'(RESET_CYCLES)) begin
          state_d = IDLE;
        end else begin
          cnt_d = cnt_q + 1'b1;
        end
      end

      default: state_d = RESET;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q      <= RESET;
      cnt_q        <= '0;
      apu_rvalid_o <= 1'b0;
      apu_result_o <= '0;
      rp_cmd_valid <= 1'b0;
      rp_cmd_op    <= '0;
      rp_cmd_a     <= '0;
      rp_cmd_b     <= '0;
    end else begin
      state_q      <= state_d;
      cnt_q        <= cnt_d;
      apu_rvalid_o <= rvalid_d;
      apu_result_o <= result_d;
      rp_cmd_valid <= cmd_valid_d;
      if (cmd_valid_d) begin
        rp_cmd_op <= apu_op_i;
        rp_cmd_a  <= apu_a_i;
        rp_cmd_b  <= apu_b_i;
      end
    end
  end

`ifndef SYNTHESIS
  // The dispatcher never issues while a multicycle request is outstanding
  always_ff @(posedge clk_i) begin
    if (rst_ni && state_q == BUSY && apu_req_i) begin
      $error("nn_coproc_top: APU request while busy");
    end
  end
`endif

endmodule
