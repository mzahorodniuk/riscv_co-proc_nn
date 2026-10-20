// Description: Reconfigurable Module of the NN co-processor around a generated
//              network (steps 15, 18). The network and the score are nn_top: the
//              Vitis HLS core of hw/xilinx/hls/nn_top.cpp with the hls4ml network
//              nnh() (RTL in rm_<x>/hls/, RMs H and Q), or the FINN design behind
//              its stream adapter nn_finn/nn_top.sv (RM F); this file only
//              connects it to the RP ports. rm_<x>/nn_weights_pkg.sv
//              (sw/host/nn_hls_export.py, nn_finn_export.py) gives RM_ID, the CRC
//              and the shape INFO reports. Results are those of the generator's
//              reference (the HLS C model, or the QONNX integer model); RDO 32..
//              (latent) answers NN_ERR_ARG (N_LAT = 0) and INFO CAPS reports
//              N_MAC = 0.
//
//              Feature extraction (nn_feat: the Vitis HLS kernel feat_top in
//              coproc/feat_hls/): the RM reads a raw window from NNMEM and
//              computes the 21 features into the feature registers, bit-exact
//              with extract_features(); a whole window is
//                FCLR; FWIN addr, 208; FFIN 1, dst; WAIT -> score
//
//              Ops (nn_coproc_pkg):
//                INFO sel   1: RM_ID, 2: WEIGHT_CRC,
//                           3: {8'b0, N_MAC, 8'b0, 8'h03 (inference, features)}
//                           4: {N_LAYERS, LAT_LAYER, N_LAT, MAX_W}
//                           16+i: layer i {RELU, 15'b0, n_in, n_out}
//                WRF2 k, b  feature[2k] = b[15:0], feature[2k+1] = b[31:16] (k = 0..10)
//                RUN  src, dst
//                           src = 0: use the feature registers; else the NNMEM bus
//                           address of 11 words {f[2k+1], f[2k]}.
//                           dst = 0: nothing; else the NNMEM bus address where 11
//                           words {recon[2k+1], recon[2k]} and the score are written.
//                           Returns 0 at once; the run continues in the background.
//                STAT       {1'b0, cycles of the last run [22:0], 6'b0, done, busy}
//                WAIT       blocks until the background job (RUN or FFIN) is done;
//                           returns the score of a run, 0 after FFIN 0
//                RDO idx    0-20: recon, 63: score, 64-84: features
//                FCLR       clears the feature accumulators and the sample count
//                FWIN a, n  accumulates n (1..2048) samples int16[n][3] at the NNMEM
//                           bus address a (4-byte aligned); answers when they are
//                           read, with the samples accumulated since FCLR
//                FFIN c, dst
//                           the 21 features of the 208 accumulated samples into the
//                           feature registers (NN_ERR_ARG unless exactly 208); answers
//                           at once and continues in the background. c = 1: then
//                           runs the network on them, as RUN 0, dst

module nn_rp
  import nn_coproc_pkg::*;
  import nn_weights_pkg::*;
(
    input  logic clk_i,
    input  logic rst_ni,

    input  logic        cmd_valid_i,
    input  logic [ 5:0] cmd_op_i,
    input  logic [31:0] cmd_a_i,
    input  logic [31:0] cmd_b_i,
    output logic        rsp_valid_o,
    output logic [31:0] rsp_data_o,

    output logic                 mem_en_o,
    output logic [          3:0] mem_we_o,
    output logic [NN_MEM_AW-1:0] mem_addr_o,
    output logic [         31:0] mem_wdata_o,
    input  logic [         31:0] mem_rdata_i,

    input  logic [NN_SPARE_W-1:0] spare_i,
    output logic [NN_SPARE_W-1:0] spare_o,
    output logic                  irq_o
);

  localparam int unsigned N_FEAT  = 21;
  localparam int unsigned N_WORDS = (N_FEAT + 1) / 2;  // 11 packed feature/recon words

  //////////////////////
  // State and memory //
  //////////////////////

  logic signed [15:0] feat_q [N_FEAT];
  logic signed [15:0] recon_q[N_FEAT];
  logic        [31:0] score_q;
  logic        [22:0] cycles_q;
  logic               done_q;
  logic               ran_q;                // at least one run or FFIN since reset
  logic               last_run_q;           // the last background job ran the network

  typedef enum logic [3:0] {
    S_IDLE,
    S_LOAD,      // read features from NNMEM
    S_LOAD_WAIT,
    S_NET,       // HLS core running
    S_STORE,     // write recon and score to NNMEM
    S_DONE,
    S_FWIN,      // read a raw window from NNMEM into the feature unit
    S_FWIN_DRAIN,
    S_FFIN       // feature unit computing the features
  } seq_e;

  seq_e                 seq_q;
  logic [         4:0]  idx_q;     // word (LOAD/STORE)
  logic [NN_MEM_AW-1:0] src_q, dst_q;
  logic                 use_dst_q;
  logic                 chain_q;   // FFIN 1: run the network after the features
  logic [NN_MEM_AW-1:0] fw_cnt_q, fw_nw_q;  // FWIN: words issued, words to read

  //////////////////////////////
  // HLS network and score    //
  //////////////////////////////

  logic                    net_start_q;
  logic                    net_done, net_ready, net_idle;
  logic [16*N_FEAT-1:0]    net_feat, net_recon;
  logic                    net_recon_vld, net_score_vld;
  logic [31:0]             net_score;

  for (genvar i = 0; i < N_FEAT; i++) begin : gen_feat
    assign net_feat[16*i+:16] = feat_q[i];
  end

  // ap_ctrl_hs: ap_start held until ap_ready; feat_q is stable while busy
  nn_top u_net (
      .ap_clk      (clk_i),
      .ap_rst_n    (rst_ni),
      .ap_start    (net_start_q),
      .ap_done     (net_done),
      .ap_idle     (net_idle),
      .ap_ready    (net_ready),
      .feat        (net_feat),
      .recon       (net_recon),
      .recon_ap_vld(net_recon_vld),
      .score       (net_score),
      .score_ap_vld(net_score_vld)
  );

  //////////////////////////
  // Feature unit (FWIN)  //
  //////////////////////////

  localparam int unsigned FWIN_MAX = 2048;  // samples per FWIN (3,072 words, < shim timeout)

  logic        fe_clr, fe_start, fe_fin_start, fe_acc_idle, fe_fin_busy;
  logic        fe_we;
  logic [ 4:0] fe_idx;
  logic [15:0] fe_val, fe_count;
  logic [NN_MEM_RD_LAT:0] fw_pipe_q;   // read tags of FWIN words

  nn_feat u_feat (
      .clk_i      (clk_i),
      .rst_ni     (rst_ni),
      .clr_i      (fe_clr),
      .start_i    (fe_start),
      .n_i        (cmd_b_i[11:0]),
      .w_valid_i  (fw_pipe_q[NN_MEM_RD_LAT]),
      .w_data_i   (mem_rdata_i),
      .acc_idle_o (fe_acc_idle),
      .count_o    (fe_count),
      .fin_start_i(fe_fin_start),
      .fin_busy_o (fe_fin_busy),
      .feat_we_o  (fe_we),
      .feat_idx_o (fe_idx),
      .feat_val_o (fe_val)
  );

  //////////////////////////////
  // Sequencer and write-back //
  //////////////////////////////

  logic [NN_MEM_RD_LAT:0] ld_pipe_q;   // read tags: valid per stage
  logic [3:0]             ld_word_q[NN_MEM_RD_LAT+1];

  // Commands
  logic        wait_pending_q, fwin_pending_q;
  logic        rsp_now;
  logic [31:0] rsp_now_data;
  logic        run_start, fwin_ok, ffin_ok;

  assign run_start    = cmd_valid_i && (cmd_op_i == NN_OP_RUN) && (seq_q == S_IDLE);
  assign fwin_ok      = (cmd_a_i[1:0] == 2'b00) && (cmd_b_i != '0) && (cmd_b_i <= FWIN_MAX);
  assign ffin_ok      = (fe_count == 16'd208);
  assign fe_clr       = cmd_valid_i && (cmd_op_i == NN_OP_FCLR) && (seq_q == S_IDLE);
  assign fe_start     = cmd_valid_i && (cmd_op_i == NN_OP_FWIN) && (seq_q == S_IDLE) && fwin_ok;
  assign fe_fin_start = cmd_valid_i && (cmd_op_i == NN_OP_FFIN) && (seq_q == S_IDLE) && ffin_ok;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      seq_q       <= S_IDLE;
      idx_q       <= '0;
      src_q       <= '0;
      dst_q       <= '0;
      use_dst_q   <= 1'b0;
      score_q     <= '0;
      cycles_q    <= '0;
      done_q      <= 1'b0;
      ran_q       <= 1'b0;
      last_run_q  <= 1'b0;
      chain_q     <= 1'b0;
      fw_cnt_q    <= '0;
      fw_nw_q     <= '0;
      fw_pipe_q   <= '0;
      ld_pipe_q   <= '0;
      net_start_q <= 1'b0;
      mem_en_o    <= 1'b0;
      mem_we_o    <= '0;
      mem_addr_o  <= '0;
      mem_wdata_o <= '0;
      for (int i = 0; i < N_FEAT; i++) begin
        feat_q[i]  <= '0;
        recon_q[i] <= '0;
      end
    end else begin
      mem_en_o <= 1'b0;
      mem_we_o <= '0;

      // Read-tag pipelines for NNMEM loads
      ld_pipe_q[0] <= 1'b0;
      fw_pipe_q[0] <= 1'b0;
      for (int s = 1; s <= NN_MEM_RD_LAT; s++) begin
        ld_pipe_q[s] <= ld_pipe_q[s-1];
        ld_word_q[s] <= ld_word_q[s-1];
        fw_pipe_q[s] <= fw_pipe_q[s-1];
      end

      // Cycles of the last background job (RUN or FFIN); FWIN answers itself
      if (seq_q != S_IDLE && seq_q != S_DONE && seq_q != S_FWIN && seq_q != S_FWIN_DRAIN)
        cycles_q <= cycles_q + 1'b1;

      // Features from the feature unit
      if (fe_we) feat_q[fe_idx] <= fe_val;

      // Feature registers
      if (cmd_valid_i && cmd_op_i == NN_OP_WRF2 && seq_q == S_IDLE && cmd_a_i < N_WORDS) begin
        feat_q[2*cmd_a_i[3:0]] <= cmd_b_i[15:0];
        if (2 * cmd_a_i + 1 < N_FEAT) feat_q[2*cmd_a_i[3:0]+1] <= cmd_b_i[31:16];
      end

      // Loaded feature words
      if (ld_pipe_q[NN_MEM_RD_LAT]) begin
        feat_q[2*ld_word_q[NN_MEM_RD_LAT]] <= mem_rdata_i[15:0];
        if (2 * ld_word_q[NN_MEM_RD_LAT] + 1 < N_FEAT)
          feat_q[2*ld_word_q[NN_MEM_RD_LAT]+1] <= mem_rdata_i[31:16];
      end

      // HLS results
      if (net_recon_vld)
        for (int i = 0; i < N_FEAT; i++) recon_q[i] <= net_recon[16*i+:16];
      if (net_score_vld) score_q <= net_score;
      if (net_ready) net_start_q <= 1'b0;

      unique case (seq_q)
        S_IDLE: begin
          if (run_start) begin
            use_dst_q  <= (cmd_b_i != '0);
            src_q      <= cmd_a_i[NN_MEM_AW+1:2];
            dst_q      <= cmd_b_i[NN_MEM_AW+1:2];
            score_q    <= '0;
            cycles_q   <= '0;
            done_q     <= 1'b0;
            ran_q      <= 1'b1;
            last_run_q <= 1'b1;
            idx_q      <= '0;
            if (cmd_a_i != '0) seq_q <= S_LOAD;
            else begin
              net_start_q <= 1'b1;
              seq_q       <= S_NET;
            end
          end else if (fe_start) begin
            src_q    <= cmd_a_i[NN_MEM_AW+1:2];
            fw_cnt_q <= '0;
            // 3 halfwords per sample, rounded up to words
            fw_nw_q  <= NN_MEM_AW'((3 * cmd_b_i[11:0] + 1) / 2);
            seq_q    <= S_FWIN;
          end else if (fe_fin_start) begin
            chain_q    <= (cmd_a_i != '0);
            use_dst_q  <= (cmd_b_i != '0);
            dst_q      <= cmd_b_i[NN_MEM_AW+1:2];
            cycles_q   <= '0;
            done_q     <= 1'b0;
            ran_q      <= 1'b1;
            last_run_q <= (cmd_a_i != '0);
            if (cmd_a_i != '0) score_q <= '0;
            seq_q      <= S_FFIN;
          end
        end

        S_FWIN: begin
          mem_en_o     <= 1'b1;
          mem_addr_o   <= src_q + fw_cnt_q;
          fw_pipe_q[0] <= 1'b1;
          fw_cnt_q     <= fw_cnt_q + 1'b1;
          if (fw_cnt_q == fw_nw_q - 1'b1) seq_q <= S_FWIN_DRAIN;
        end

        S_FWIN_DRAIN: begin
          // every word back and through the accumulators
          if (fw_pipe_q == '0 && fe_acc_idle) seq_q <= S_IDLE;
        end

        S_FFIN: begin
          // the unit left F_IDLE on the edge that entered S_FFIN, and its last
          // feature write lands before it is idle again
          if (!fe_fin_busy) begin
            idx_q <= '0;
            if (chain_q) begin
              net_start_q <= 1'b1;
              seq_q       <= S_NET;
            end else seq_q <= S_IDLE;
          end
        end

        S_LOAD: begin
          mem_en_o     <= 1'b1;
          mem_addr_o   <= src_q + NN_MEM_AW'(idx_q);
          ld_pipe_q[0] <= 1'b1;
          ld_word_q[0] <= idx_q[3:0];
          if (idx_q == 5'(N_WORDS - 1)) seq_q <= S_LOAD_WAIT;
          else idx_q <= idx_q + 1'b1;
        end

        S_LOAD_WAIT: begin
          if (ld_pipe_q == '0) begin
            idx_q       <= '0;
            net_start_q <= 1'b1;
            seq_q       <= S_NET;
          end
        end

        S_NET: begin
          // recon and score are latched by the cycle of ap_done at the latest
          if (net_done) seq_q <= use_dst_q ? S_STORE : S_DONE;
        end

        S_STORE: begin
          mem_en_o   <= 1'b1;
          mem_we_o   <= 4'hF;
          mem_addr_o <= dst_q + NN_MEM_AW'(idx_q);
          if (idx_q == 5'(N_WORDS)) begin
            mem_wdata_o <= score_q;
            seq_q       <= S_DONE;
          end else begin
            mem_wdata_o <= {(2 * idx_q + 1 < N_FEAT) ? recon_q[2*idx_q[3:0]+1] : 16'sd0,
                            recon_q[2*idx_q[3:0]]};
            idx_q       <= idx_q + 1'b1;
          end
        end

        S_DONE: begin
          done_q <= 1'b1;
          seq_q  <= S_IDLE;
          idx_q  <= '0;
        end

        default: seq_q <= S_IDLE;
      endcase
    end
  end

  ///////////////
  // Responses //
  ///////////////

  logic busy;
  assign busy = (seq_q != S_IDLE);

  function automatic logic [31:0] layer_info(input logic [31:0] sel);
    for (int i = 0; i < N_LAYERS; i++)
      if (sel == NN_INFO_LAYER + i)
        return {LAYER_RELU[i], 15'b0, 8'(LAYER_N_IN[i]), 8'(LAYER_N_OUT[i])};
    return NN_ERR_ARG;
  endfunction

  function automatic logic [31:0] rdo(input logic [31:0] i);
    if (i < N_FEAT) return 32'(recon_q[i[4:0]]);
    if (i >= 64 && i < 64 + N_FEAT) return 32'(feat_q[5'(i - 64)]);
    if (i == 63) return score_q;
    return NN_ERR_ARG;
  endfunction

  always_comb begin
    rsp_now      = 1'b0;
    rsp_now_data = '0;
    if (cmd_valid_i) begin
      rsp_now = 1'b1;
      unique case (cmd_op_i)
        NN_OP_INFO: begin
          unique case (cmd_a_i)
            NN_INFO_RM_ID: rsp_now_data = RM_ID;
            NN_INFO_CRC:   rsp_now_data = WEIGHT_CRC;
            NN_INFO_CAPS:  rsp_now_data = {8'b0, 8'(N_MAC), 8'b0, 8'h03};
            NN_INFO_SHAPE: rsp_now_data = {8'(N_LAYERS), 8'(LAT_LAYER), 8'(N_LAT), 8'(MAX_W)};
            default:       rsp_now_data = layer_info(cmd_a_i);
          endcase
        end
        NN_OP_WRF2: rsp_now_data = (busy || cmd_a_i >= N_WORDS) ? NN_ERR_ARG : '0;
        NN_OP_RUN:  rsp_now_data = busy ? NN_ERR_ARG : '0;
        NN_OP_STAT: rsp_now_data = {1'b0, cycles_q, 6'b0, done_q, busy};
        NN_OP_WAIT: begin
          if (busy) rsp_now = 1'b0;  // answered when the job ends
          else rsp_now_data = !ran_q ? NN_ERR_ARG : last_run_q ? score_q : '0;
        end
        NN_OP_RDO:  rsp_now_data = rdo(cmd_a_i);
        NN_OP_FCLR: rsp_now_data = busy ? NN_ERR_ARG : '0;
        NN_OP_FWIN: begin
          if (busy || !fwin_ok) rsp_now_data = NN_ERR_ARG;
          else rsp_now = 1'b0;     // answered when the window is read
        end
        NN_OP_FFIN: rsp_now_data = (busy || !ffin_ok) ? NN_ERR_ARG : '0;
        default:    rsp_now_data = NN_ERR_UNSUPPORTED;
      endcase
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rsp_valid_o    <= 1'b0;
      rsp_data_o     <= '0;
      wait_pending_q <= 1'b0;
      fwin_pending_q <= 1'b0;
    end else begin
      rsp_valid_o <= 1'b0;
      if (rsp_now) begin
        rsp_valid_o <= 1'b1;
        rsp_data_o  <= rsp_now_data;
      end else if (cmd_valid_i && cmd_op_i == NN_OP_WAIT) begin
        wait_pending_q <= 1'b1;
      end else if (cmd_valid_i && cmd_op_i == NN_OP_FWIN) begin
        fwin_pending_q <= 1'b1;
      end else if (wait_pending_q && seq_q == S_IDLE) begin
        // Back in S_IDLE: the job, its write-backs and the NNMEM store are finished
        rsp_valid_o    <= 1'b1;
        rsp_data_o     <= last_run_q ? score_q : '0;
        wait_pending_q <= 1'b0;
      end else if (fwin_pending_q && seq_q == S_IDLE) begin
        rsp_valid_o    <= 1'b1;
        rsp_data_o     <= 32'(fe_count);
        fwin_pending_q <= 1'b0;
      end
    end
  end

  assign spare_o = NN_SPARE_W'(1) << NN_SPARE_RM_PRESENT;
  assign irq_o   = 1'b0;

endmodule
