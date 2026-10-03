// Description: Autoencoder Reconfigurable Module of the NN co-processor. The
//              network itself (shape, weights, biases, multipliers, input scale,
//              RM_ID) comes from the rm_<x>/nn_weights_pkg.sv compiled with this
//              file, so every network RM shares this RTL. Any chain of fully
//              connected layers with 21 inputs and 21 outputs fits: the depth,
//              the widths and the latent layer are package parameters.
//
//              Bit-exact with infer() in sw/SoC/examples/ae_common/ae_kernel.h:
//                h   = clamp(round(feat * IN_SCALE_RECIP >> 30), +-2047)
//                acc = sum(h * w) + b;  ReLU on acc where LAYER_RELU
//                y   = round(acc * m >> 30), clamp +-2047 (hidden layers),
//                      int16 cast (last layer)
//                score = sum |recon - feat|
//              round() is round-half-away-from-zero, as rshift_round() in C.
//
//              Datapath: N_MAC output-stationary MAC lanes (lane j computes output
//              o = pass * N_MAC + j), then one shared, pipelined requantisation
//              unit that also adds the bias.
//
//              Feature extraction (step 11, nn_feat.sv): the RM reads a raw window
//              from NNMEM and computes the 21 features into the feature registers,
//              bit-exact with extract_features(); a whole window is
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
//                RDO idx    0-20: recon, 32..32+N_LAT-1: latent, 63: score,
//                           64-84: features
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
  localparam int unsigned WA_W    = $clog2(W_DEPTH);
  localparam int unsigned OA_W    = $clog2(N_OUTS);
  localparam int unsigned LANE_W  = $clog2(N_MAC) > 0 ? $clog2(N_MAC) : 1;
  localparam int unsigned LAYER_W = $clog2(N_LAYERS) > 0 ? $clog2(N_LAYERS) : 1;
  localparam int unsigned LAT_W   = $clog2(N_LAT) > 0 ? $clog2(N_LAT) : 1;
  localparam logic [LAYER_W-1:0] LAST = LAYER_W'(N_LAYERS - 1);

  localparam logic signed [31:0] AQMAX = 32'sd2047;

  //////////////////////
  // State and memory //
  //////////////////////

  logic signed [15:0] feat_q  [N_FEAT];
  logic signed [15:0] recon_q [N_FEAT];
  logic signed [15:0] latent_q[N_LAT];
  logic signed [15:0] act_q   [2][MAX_W];   // ping-pong activation buffers (int12 codes)
  logic        [31:0] score_q;
  logic        [22:0] cycles_q;
  logic               done_q;
  logic               ran_q;                // at least one run or FFIN since reset
  logic               last_run_q;           // the last background job ran the network

  // Sequencer
  typedef enum logic [3:0] {
    S_IDLE,
    S_LOAD,      // read features from NNMEM
    S_LOAD_WAIT,
    S_INREQ,     // requantise the features into act_q[0]
    S_INREQ_DRAIN,
    S_MAC,       // one pass of a layer
    S_MAC_DRAIN,
    S_REQ,       // requantise the pass's lanes
    S_REQ_DRAIN,
    S_STORE,     // write recon and score to NNMEM
    S_DONE,
    S_FWIN,      // read a raw window from NNMEM into the feature unit
    S_FWIN_DRAIN,
    S_FFIN       // feature unit computing the features
  } seq_e;

  seq_e              seq_q;
  logic [LAYER_W-1:0] layer_q;
  logic [       2:0] pass_q;
  logic [       5:0] idx_q;     // input index (MAC), lane or feature index (REQ/INREQ), word (LOAD/STORE)
  logic [NN_MEM_AW-1:0] src_q, dst_q;
  logic              use_dst_q;
  logic              chain_q;   // FFIN 1: run the network after the features
  logic [NN_MEM_AW-1:0] fw_cnt_q, fw_nw_q;  // FWIN: words issued, words to read

  ////////////////////
  // Lanes and ROMs //
  ////////////////////

  // Issue stage -> S1 (ROM and activation read) -> S2 (multiply-accumulate)
  logic                      mac_issue;
  logic [WA_W-1:0]           mac_waddr;
  logic                      s1_valid, s1_first;
  logic signed [15:0]        s1_x;
  logic signed [31:0]        acc_q[N_MAC];

  (* rom_style = "distributed" *) logic signed [11:0] w_rom_q[N_MAC];
  logic signed [31:0] prod[N_MAC];

  // 32-bit context: both operands are sign-extended before the multiply
  for (genvar j = 0; j < N_MAC; j++) begin : gen_prod
    assign prod[j] = s1_x * w_rom_q[j];
  end

  always_comb begin
    mac_issue = (seq_q == S_MAC);
    mac_waddr = WA_W'(LAYER_WBASE[layer_q] + pass_q * LAYER_N_IN[layer_q] + idx_q);
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      s1_valid <= 1'b0;
      s1_first <= 1'b0;
      s1_x     <= '0;
      for (int j = 0; j < N_MAC; j++) begin
        w_rom_q[j] <= '0;
        acc_q[j]   <= '0;
      end
    end else begin
      s1_valid <= mac_issue;
      s1_first <= mac_issue && (idx_q == '0);
      s1_x     <= act_q[layer_q[0]][idx_q[4:0]];
      for (int j = 0; j < N_MAC; j++) begin
        w_rom_q[j] <= W_ROM[j][mac_waddr];
        if (s1_valid) acc_q[j] <= (s1_first ? 32'sd0 : acc_q[j]) + prod[j];
      end
    end
  end

  ///////////////////////////////////////
  // Requantisation unit (2 registers) //
  ///////////////////////////////////////

  typedef enum logic [1:0] {
    D_ACT,    // write act_q[buf][o]
    D_RECON   // write recon_q[o], accumulate the score
  } dst_e;

  logic               rq_issue;
  logic signed [31:0] rq_v;
  logic        [31:0] rq_m;
  logic               rq_relu, rq_clamp;
  dst_e               rq_dst;
  logic               rq_buf;
  logic [5:0]         rq_o;
  logic               rq_latent;

  // R1: operands registered
  logic               r1_valid, r1_relu, r1_clamp, r1_buf, r1_latent;
  dst_e               r1_dst;
  logic [5:0]         r1_o;
  logic signed [31:0] r1_v;
  logic        [31:0] r1_m;
  // R2: product registered
  logic               r2_valid, r2_clamp, r2_buf, r2_latent;
  dst_e               r2_dst;
  logic [5:0]         r2_o;
  logic signed [63:0] r2_p;

  // R1 product in 64-bit context: signed operand times non-negative multiplier
  logic signed [63:0] r1_vr, r1_mm, r1_prod;
  assign r1_vr   = (r1_relu && r1_v < 0) ? 64'sd0 : 64'(r1_v);
  assign r1_mm   = $signed({32'b0, r1_m});
  assign r1_prod = r1_vr * r1_mm;

  // Result of R2: round half away from zero, >> 30, then clamp or int16 cast
  logic signed [63:0] r2_mag, r2_rnd;
  logic signed [31:0] r2_y;
  logic signed [15:0] r2_out;

  always_comb begin
    r2_mag = r2_p[63] ? -r2_p : r2_p;
    r2_rnd = (r2_mag + 64'sd536870912) >>> 30;
    r2_y   = 32'(r2_p[63] ? -r2_rnd : r2_rnd);
    if (r2_clamp) r2_out = 16'((r2_y > AQMAX) ? AQMAX : (r2_y < -AQMAX) ? -AQMAX : r2_y);
    else          r2_out = r2_y[15:0];
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      r1_valid <= 1'b0;
      r2_valid <= 1'b0;
      r1_v <= '0; r1_m <= '0; r1_relu <= 1'b0; r1_clamp <= 1'b0; r1_dst <= D_ACT;
      r1_buf <= 1'b0; r1_o <= '0; r1_latent <= 1'b0;
      r2_p <= '0; r2_clamp <= 1'b0; r2_dst <= D_ACT; r2_buf <= 1'b0; r2_o <= '0; r2_latent <= 1'b0;
    end else begin
      r1_valid  <= rq_issue;
      r1_v      <= rq_v;
      r1_m      <= rq_m;
      r1_relu   <= rq_relu;
      r1_clamp  <= rq_clamp;
      r1_dst    <= rq_dst;
      r1_buf    <= rq_buf;
      r1_o      <= rq_o;
      r1_latent <= rq_latent;

      r2_valid  <= r1_valid;
      r2_p      <= r1_prod;
      r2_clamp  <= r1_clamp;
      r2_dst    <= r1_dst;
      r2_buf    <= r1_buf;
      r2_o      <= r1_o;
      r2_latent <= r1_latent;
    end
  end

  // Issue into the requantisation unit
  logic [OA_W-1:0] rq_oidx;
  logic [5:0]      lane_o;

  always_comb begin
    lane_o    = 6'(pass_q * N_MAC + idx_q);
    rq_oidx   = OA_W'(LAYER_OBASE[layer_q] + lane_o);
    rq_issue  = 1'b0;
    rq_v      = '0;
    rq_m      = '0;
    rq_relu   = 1'b0;
    rq_clamp  = 1'b1;
    rq_dst    = D_ACT;
    rq_buf    = 1'b0;
    rq_o      = '0;
    rq_latent = 1'b0;
    if (seq_q == S_INREQ) begin
      rq_issue = 1'b1;
      rq_v     = 32'(feat_q[idx_q[4:0]]);
      rq_m     = IN_SCALE_RECIP;
      rq_buf   = 1'b0;
      rq_o     = idx_q;
    end else if (seq_q == S_REQ) begin
      rq_issue  = 1'b1;
      rq_v      = acc_q[idx_q[LANE_W-1:0]] + B_ROM[rq_oidx];
      rq_m      = M_ROM[rq_oidx];
      rq_relu   = LAYER_RELU[layer_q];
      rq_clamp  = (layer_q != LAST);
      rq_dst    = (layer_q == LAST) ? D_RECON : D_ACT;
      rq_buf    = ~layer_q[0];
      rq_o      = lane_o;
      rq_latent = (layer_q == LAYER_W'(LAT_LAYER));
    end
  end

  // |recon - feat| of the value leaving R2 (the score term)
  logic signed [31:0] r2_diff;
  logic        [31:0] r2_absdiff;
  assign r2_diff    = 32'(r2_out) - 32'(feat_q[r2_o[4:0]]);
  assign r2_absdiff = $unsigned((r2_diff < 0) ? -r2_diff : r2_diff);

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
  logic                   last_pass, run_start;
  logic [5:0]             n_lanes;     // valid lanes in this pass

  always_comb begin
    last_pass = (32'(pass_q) == LAYER_PASSES[layer_q] - 1);
    n_lanes   = 6'((LAYER_N_OUT[layer_q] - pass_q * N_MAC > N_MAC) ? N_MAC :
                   LAYER_N_OUT[layer_q] - pass_q * N_MAC);
  end

  // Commands
  logic        wait_pending_q, fwin_pending_q;
  logic        rsp_now;
  logic [31:0] rsp_now_data;

  logic fwin_ok, ffin_ok;

  assign run_start = cmd_valid_i && (cmd_op_i == NN_OP_RUN) && (seq_q == S_IDLE);
  assign fwin_ok   = (cmd_a_i[1:0] == 2'b00) && (cmd_b_i != '0) && (cmd_b_i <= FWIN_MAX);
  assign ffin_ok   = (fe_count == 16'd208);
  assign fe_clr       = cmd_valid_i && (cmd_op_i == NN_OP_FCLR) && (seq_q == S_IDLE);
  assign fe_start     = cmd_valid_i && (cmd_op_i == NN_OP_FWIN) && (seq_q == S_IDLE) && fwin_ok;
  assign fe_fin_start = cmd_valid_i && (cmd_op_i == NN_OP_FFIN) && (seq_q == S_IDLE) && ffin_ok;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      seq_q     <= S_IDLE;
      layer_q   <= '0;
      pass_q    <= '0;
      idx_q     <= '0;
      src_q     <= '0;
      dst_q     <= '0;
      use_dst_q <= 1'b0;
      score_q   <= '0;
      cycles_q  <= '0;
      done_q    <= 1'b0;
      ran_q     <= 1'b0;
      last_run_q <= 1'b0;
      chain_q   <= 1'b0;
      fw_cnt_q  <= '0;
      fw_nw_q   <= '0;
      fw_pipe_q <= '0;
      ld_pipe_q <= '0;
      mem_en_o    <= 1'b0;
      mem_we_o    <= '0;
      mem_addr_o  <= '0;
      mem_wdata_o <= '0;
      for (int i = 0; i < N_FEAT; i++) begin
        feat_q[i]  <= '0;
        recon_q[i] <= '0;
      end
      for (int b = 0; b < 2; b++) for (int i = 0; i < MAX_W; i++) act_q[b][i] <= '0;
      for (int i = 0; i < N_LAT; i++) latent_q[i] <= '0;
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

      // Requantisation results
      if (r2_valid) begin
        if (r2_dst == D_ACT) act_q[r2_buf][r2_o[4:0]] <= r2_out;
        else begin
          recon_q[r2_o[4:0]] <= r2_out;
          score_q <= score_q + r2_absdiff;
        end
        if (r2_latent) latent_q[r2_o[LAT_W-1:0]] <= r2_out;
      end

      unique case (seq_q)
        S_IDLE: begin
          if (run_start) begin
            use_dst_q <= (cmd_b_i != '0);
            src_q     <= cmd_a_i[NN_MEM_AW+1:2];
            dst_q     <= cmd_b_i[NN_MEM_AW+1:2];
            score_q   <= '0;
            cycles_q  <= '0;
            done_q    <= 1'b0;
            ran_q     <= 1'b1;
            last_run_q <= 1'b1;
            idx_q     <= '0;
            seq_q     <= (cmd_a_i != '0) ? S_LOAD : S_INREQ;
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
            if (chain_q) seq_q <= S_INREQ;
            else         seq_q <= S_IDLE;
          end
        end

        S_LOAD: begin
          mem_en_o     <= 1'b1;
          mem_addr_o   <= src_q + NN_MEM_AW'(idx_q);
          ld_pipe_q[0] <= 1'b1;
          ld_word_q[0] <= idx_q[3:0];
          if (idx_q == 6'(N_WORDS - 1)) seq_q <= S_LOAD_WAIT;
          else idx_q <= idx_q + 1'b1;
        end

        S_LOAD_WAIT: begin
          if (ld_pipe_q == '0) begin
            idx_q <= '0;
            seq_q <= S_INREQ;
          end
        end

        S_INREQ: begin
          if (idx_q == 6'(N_FEAT - 1)) begin
            idx_q   <= '0;
            seq_q   <= S_INREQ_DRAIN;
            layer_q <= '0;
            pass_q  <= '0;
          end else idx_q <= idx_q + 1'b1;
        end

        S_INREQ_DRAIN: begin
          // act_q[0] complete after three cycles; then layer 0, pass 0
          if (idx_q == 6'd2) begin
            idx_q <= '0;
            seq_q <= S_MAC;
          end else idx_q <= idx_q + 1'b1;
        end

        S_MAC: begin
          if (32'(idx_q) == LAYER_N_IN[layer_q] - 1) begin
            idx_q <= '0;
            seq_q <= S_MAC_DRAIN;
          end else idx_q <= idx_q + 1'b1;
        end

        S_MAC_DRAIN: begin
          // S1 and S2 empty after two cycles
          if (idx_q == 6'd1) begin
            idx_q <= '0;
            seq_q <= S_REQ;
          end else idx_q <= idx_q + 1'b1;
        end

        S_REQ: begin
          if (idx_q == n_lanes - 1) begin
            idx_q <= '0;
            seq_q <= S_REQ_DRAIN;
          end else idx_q <= idx_q + 1'b1;
        end

        S_REQ_DRAIN: begin
          // Requantisation results written after three cycles
          if (idx_q == 6'd2) begin
            idx_q <= '0;
            if (!last_pass) begin
              pass_q <= pass_q + 1'b1;
              seq_q  <= S_MAC;
            end else if (layer_q != LAST) begin
              layer_q <= layer_q + 1'b1;
              pass_q  <= '0;
              seq_q   <= S_MAC;
            end else begin
              seq_q <= use_dst_q ? S_STORE : S_DONE;
            end
          end else idx_q <= idx_q + 1'b1;
        end

        S_STORE: begin
          mem_en_o   <= 1'b1;
          mem_we_o   <= 4'hF;
          mem_addr_o <= dst_q + NN_MEM_AW'(idx_q);
          if (idx_q == 6'(N_WORDS)) begin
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
    if (i >= 32 && i < 32 + N_LAT) return 32'(latent_q[LAT_W'(i - 32)]);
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

`ifndef SYNTHESIS
  initial begin
    if (N_MAC * 8 < MAX_W) $fatal(1, "nn_rp: N_MAC too small for the pass counter");
    if (MAX_W > 32) $fatal(1, "nn_rp: layers wider than 32 need wider activation indices");
  end
`endif

endmodule
