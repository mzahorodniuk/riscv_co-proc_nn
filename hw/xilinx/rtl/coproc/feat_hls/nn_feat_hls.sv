// Description: Feature-extraction unit of the network RMs on the Vitis HLS kernel
//              feat_top (hw/xilinx/hls/feat/feat_top.cpp, step 15 stage 2): a thin
//              wrapper named and ported as the hand-written nn_feat.sv it replaced
//              (module nn_feat), so nn_hls/nn_rp.sv instantiates it as before.
//              The features are the same, bit for bit.
//
//              Commands to the kernel (op bits CLR 1, WIN 2, FIN 4):
//                clr_i        noted, and the count reads 0 at once; the clear goes
//                             to the kernel with the next WIN (op CLR | WIN), so
//                             no kernel run sits in front of the words
//                start_i      op WIN with n_i (| CLR if one is pending)
//                fin_start_i  op FIN; fin_busy_o from the next cycle until the last
//                             feature is written
//              nn_rp issues all three only while the unit is idle (no WIN or FIN in
//              the kernel), so the kernel is always idle when one is launched.
//
//              The words of a FWIN come one per cycle, NN_MEM_RD_LAT + 1 cycles
//              after start_i, with no backpressure: an 8-deep skid FIFO in front
//              of the kernel's stream absorbs its start latency, then the WIN loop
//              takes one word per cycle (II = 1).
//
//              The kernel writes each feature as soon as it has it, {index, value}
//              on an ap_fifo that is never full; the wrapper registers it onto
//              feat_we_o / feat_idx_o / feat_val_o like nn_feat's.
//
//              Statics of the kernel have no reset: a clear is pending out of reset.

module nn_feat (
    input logic clk_i,
    input logic rst_ni,

    input logic        clr_i,       // clear the accumulators and the sample count
    input logic        start_i,     // a new FWIN: the next word starts a sample
    input logic [11:0] n_i,         // samples in the FWIN (with start_i)
    input logic        w_valid_i,   // a word of the window
    input logic [31:0] w_data_i,
    output logic       acc_idle_o,  // no sample in the accumulation pipeline
    output logic [15:0] count_o,    // samples accumulated since the last clear (saturates)

    input  logic       fin_start_i,
    output logic       fin_busy_o,
    output logic       feat_we_o,
    output logic [4:0] feat_idx_o,
    output logic [15:0] feat_val_o
);

  localparam logic [2:0] OP_CLR = 3'd1, OP_WIN = 3'd2, OP_FIN = 3'd4;
  localparam int unsigned FIFO_AW = 3;  // 8 words

  ///////////////
  // Skid FIFO //
  ///////////////

  logic [31:0]        fifo_mem[2**FIFO_AW];
  logic [FIFO_AW-1:0] wr_q, rd_q;
  logic [FIFO_AW:0]   used_q;
  logic               win_read;

  always_ff @(posedge clk_i) if (w_valid_i) fifo_mem[wr_q] <= w_data_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      wr_q   <= '0;
      rd_q   <= '0;
      used_q <= '0;
    end else begin
      if (w_valid_i) wr_q <= wr_q + 1'b1;
      if (win_read) rd_q <= rd_q + 1'b1;
      used_q <= used_q + (FIFO_AW+1)'(w_valid_i) - (FIFO_AW+1)'(win_read);
    end
  end

  ////////////
  // Kernel //
  ////////////

  logic         ap_start_q, ap_done, ap_ready;
  logic [ 2:0]  op_q;
  logic [11:0]  n_q;
  logic         clr_pend_q;   // FCLR not yet sent to the kernel
  logic         win_q;        // a WIN launched and not done
  logic         fin_q;        // a FIN launched, features not all written
  logic         done_q;       // ap_done, a cycle late
  logic [15:0]  cnt_q;
  logic [20:0]  k_feat;
  logic         k_feat_we, k_cnt_vld;
  logic [15:0]  k_cnt;

  feat_top u_kernel (
      .ap_clk      (clk_i),
      .ap_rst_n    (rst_ni),
      .ap_start    (ap_start_q),
      .ap_done     (ap_done),
      .ap_idle     (),
      .ap_ready    (ap_ready),
      .op          (op_q),
      .n           (n_q),
      .win_dout    (fifo_mem[rd_q]),
      .win_empty_n (used_q != '0),
      .win_read    (win_read),
      .feat_din    (k_feat),
      .feat_full_n (1'b1),
      .feat_write  (k_feat_we),
      .count       (k_cnt),
      .count_ap_vld(k_cnt_vld)
  );

  // ap_ctrl_hs: ap_start, op and n held until ap_ready
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      ap_start_q <= 1'b0;
      op_q       <= '0;
      n_q        <= '0;
      clr_pend_q <= 1'b1;
      win_q      <= 1'b0;
      fin_q      <= 1'b0;
      done_q     <= 1'b0;
      cnt_q      <= '0;
      feat_we_o  <= 1'b0;
    end else begin
      feat_we_o <= k_feat_we;
      done_q    <= ap_done;
      if (ap_ready) ap_start_q <= 1'b0;

      if (clr_i) begin
        clr_pend_q <= 1'b1;
        cnt_q      <= '0;
      end else if (k_cnt_vld) begin
        cnt_q <= k_cnt;
      end

      // The last feature is out of the kernel by ap_done, and on feat_we_o a
      // cycle later: busy until the edge that writes it into nn_rp. A launch
      // below overrides.
      if (ap_done) win_q <= 1'b0;
      if (done_q) fin_q <= 1'b0;

      if (start_i) begin
        ap_start_q <= 1'b1;
        op_q       <= OP_WIN | (clr_pend_q ? OP_CLR : 3'd0);
        n_q        <= n_i;
        clr_pend_q <= 1'b0;
        win_q      <= 1'b1;
      end else if (fin_start_i) begin
        ap_start_q <= 1'b1;
        op_q       <= OP_FIN;
        fin_q      <= 1'b1;
      end
    end
  end

  always_ff @(posedge clk_i) {feat_idx_o, feat_val_o} <= k_feat;

  assign acc_idle_o = !win_q && (used_q == '0);
  assign count_o    = cnt_q;
  assign fin_busy_o = fin_q;

`ifndef SYNTHESIS
  // Simulation checks: the FIFO never overflows, the kernel is idle at a launch
  int unsigned used_max = 0;
  always_ff @(posedge clk_i) begin
    if (rst_ni) begin
      if (32'(used_q) > used_max) used_max = 32'(used_q);
      if (w_valid_i && !win_read && used_q == (FIFO_AW+1)'(2**FIFO_AW))
        $error("nn_feat (HLS): skid FIFO overflow");
      if ((start_i || fin_start_i) && (ap_start_q || win_q || fin_q))
        $error("nn_feat (HLS): launch while the kernel is busy");
    end
  end
  final $display("nn_feat (HLS): skid FIFO held at most %0d of %0d words", used_max, 2**FIFO_AW);
`endif

endmodule
