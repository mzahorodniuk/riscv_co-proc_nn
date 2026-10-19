// Description: Network and score of a FINN network RM (step 18, RM F), with the
//              ports of the Vitis HLS core nn_top (hw/xilinx/hls/nn_top.cpp) that
//              nn_hls/nn_rp.sv drives, so a FINN RM uses that wrapper unchanged.
//
//              The FINN dataflow design (rm_<x>/finn/finn_design.v, top
//              finn_design, built by hw/xilinx/finn/build.py) takes the 21 Q2.14
//              features as an AXI-Stream of FINN_IN_SIMD INT16 elements per beat
//              and returns the last layer's accumulators, FINN_OUT_PE elements per
//              beat. What FINN leaves outside its dataflow partition is done here,
//              from the parameters sw/host/nn_finn_export.py writes into
//              rm_<x>/nn_weights_pkg.sv:
//                recon[i] = sat16((acc[i] + FINN_OUT_BIAS[i]) * 2^FINN_OUT_SHIFT)
//                           (a right shift floors, as the model's output Quant)
//                score    = sum |recon[i] - feat[i]|
//              Elements are packed little-endian in tdata (element 0 in the LSBs).
//
//              ap_ctrl_hs as the HLS core: ap_start is held until ap_ready (one
//              cycle, when the run starts); ap_done, recon_ap_vld and
//              score_ap_vld pulse together when recon and score are final. One
//              window at a time; the output stream is always accepted, so the
//              design cannot stall on a full FIFO.

module nn_top
  import nn_weights_pkg::*;
(
    input  logic          ap_clk,
    input  logic          ap_rst_n,
    input  logic          ap_start,
    output logic          ap_done,
    output logic          ap_idle,
    output logic          ap_ready,
    input  logic [16*21-1:0] feat,
    output logic [16*21-1:0] recon,
    output logic          recon_ap_vld,
    output logic [31:0]   score,
    output logic          score_ap_vld
);

  localparam int unsigned N_FEAT   = 21;
  localparam int unsigned IN_BEATS = N_FEAT / FINN_IN_SIMD;
  localparam int unsigned OUT_BEATS = N_FEAT / FINN_OUT_PE;
  localparam int unsigned ACC_W    = 32;

  // FINN design
  logic                  s_valid, s_ready, m_valid;
  logic [FINN_IN_W-1:0]  s_data;
  logic [FINN_OUT_W-1:0] m_data;

  finn_design u_finn (
      .ap_clk          (ap_clk),
      .ap_rst_n        (ap_rst_n),
      .s_axis_0_tdata  (s_data),
      .s_axis_0_tvalid (s_valid),
      .s_axis_0_tready (s_ready),
      .m_axis_0_tdata  (m_data),
      .m_axis_0_tvalid (m_valid),
      .m_axis_0_tready (1'b1)
  );

  typedef enum logic [1:0] {S_IDLE, S_RUN, S_SCORE, S_DONE} state_e;
  state_e state_q;

  logic [4:0]             in_q, out_q, sc_q;   // input beats sent, output beats got, score index
  logic signed [ACC_W-1:0] acc_q [N_FEAT];
  logic signed [15:0]      feat_q[N_FEAT];
  logic signed [15:0]      recon_q[N_FEAT];
  logic [31:0]             score_q;

  // input beat in_q: features in_q*SIMD .. in_q*SIMD+SIMD-1, element 0 in the LSBs
  always_comb begin
    s_data = '0;
    for (int unsigned e = 0; e < FINN_IN_SIMD; e++) s_data[16*e+:16] = feat_q[in_q*FINN_IN_SIMD+e];
  end
  assign s_valid = (state_q == S_RUN) && (in_q < 5'(IN_BEATS));

  // recon of feature sc_q: bias, shift (arithmetic, so a right shift floors), saturation
  logic signed [ACC_W+8:0] r_full;
  logic signed [15:0]      r_sat;
  logic signed [16:0]      r_diff;           // |r_diff| <= 65,535
  logic        [16:0]      r_abs;
  always_comb begin
    r_full = (ACC_W + 9)'(acc_q[sc_q]) + (ACC_W + 9)'(FINN_OUT_BIAS[sc_q]);
    if (FINN_OUT_SHIFT >= 0) r_full = r_full <<< FINN_OUT_SHIFT;
    else r_full = r_full >>> (-FINN_OUT_SHIFT);
    if (r_full > 32767) r_sat = 16'sd32767;
    else if (r_full < -32768) r_sat = -16'sd32768;
    else r_sat = 16'(r_full);
    r_diff = 17'(r_sat) - 17'(feat_q[sc_q]);
    r_abs  = r_diff[16] ? 17'(-r_diff) : 17'(r_diff);
  end

  always_ff @(posedge ap_clk) begin
    if (!ap_rst_n) begin
      state_q <= S_IDLE;
      in_q    <= '0;
      out_q   <= '0;
      sc_q    <= '0;
      score_q <= '0;
    end else begin
      unique case (state_q)
        S_IDLE: begin
          if (ap_start) begin
            for (int i = 0; i < N_FEAT; i++) feat_q[i] <= feat[16*i+:16];
            in_q    <= '0;
            out_q   <= '0;
            sc_q    <= '0;
            score_q <= '0;
            state_q <= S_RUN;
          end
        end
        S_RUN: begin
          if (s_valid && s_ready) in_q <= in_q + 1'b1;
          if (m_valid) begin
            for (int unsigned e = 0; e < FINN_OUT_PE; e++)
              acc_q[out_q*FINN_OUT_PE+e] <= ACC_W'(signed'(m_data[FINN_OUT_EW*e+:FINN_OUT_EW]));
            out_q <= out_q + 1'b1;
            if (out_q == 5'(OUT_BEATS - 1)) state_q <= S_SCORE;
          end
        end
        S_SCORE: begin
          recon_q[sc_q] <= r_sat;
          score_q       <= score_q + 32'(r_abs);
          sc_q          <= sc_q + 1'b1;
          if (sc_q == 5'(N_FEAT - 1)) state_q <= S_DONE;
        end
        S_DONE: state_q <= S_IDLE;
        default: state_q <= S_IDLE;
      endcase
    end
  end

  assign ap_ready     = (state_q == S_IDLE) && ap_start;
  assign ap_idle      = (state_q == S_IDLE);
  assign ap_done      = (state_q == S_DONE);
  assign recon_ap_vld = ap_done;
  assign score_ap_vld = ap_done;
  assign score        = score_q;
  for (genvar i = 0; i < N_FEAT; i++) begin : gen_recon
    assign recon[16*i+:16] = recon_q[i];
  end

endmodule
