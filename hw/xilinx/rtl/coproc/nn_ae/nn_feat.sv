// Description: Feature-extraction unit of the network RM (step 11). nn_rp feeds it
//              the words of a raw window read from NNMEM (FWIN) and starts the
//              finalisation (FFIN); it writes the 21 features into nn_rp's
//              feature registers, one per cycle on the feat_* port.
//
//              Bit-exact with extract_features() in
//              sw/SoC/examples/ae_common/ae_kernel.h (and lib/fixed_features.py of
//              the Python reference), for a window of N = 208 samples:
//                feat[0+a]  = max |x|           feat[3+a]  = min x
//                feat[6+a]  = max x             feat[12+a] = div_n(S)
//                feat[9+a]  = div_n(isqrt(T))   T = N * Q       (rms)
//                feat[15+a] = div_n(isqrt(V))   V = max(T - S^2, 0)   (std)
//                feat[18+k] = corr(i, j) for (0,1) (0,2) (1,2):
//                             num = N * C_ij - S_i * S_j, den = isqrt(V_i) * isqrt(V_j)
//                             0 if den = 0; else floor(|num| << 14 / den) with the
//                             sign of num, clamped to +-16384
//              with S, Q, C the sums of x, x^2 and x*y, div_n(v) = round_half_away(
//              v * 20165 >> 22), and every result cast to int16 as C does.
//              All intermediate values stay below 2^47 for N = 208.
//
//              Input format: int16[n][3] packed little-endian into 32-bit words,
//              so three words carry two samples: {y0,x0} {x1,z0} {z1,y1}.
//
//              Accumulation: one sample per word at most, so it keeps up with one
//              read per cycle. Six 16x24 MACs accumulate N * Q and N * C directly
//              (x * 208y), one DSP each with the 48-bit sum in its P register
//              (synchronous clear, no asynchronous reset, so it maps into the DSP).
//              max |x| is max(max x, -min x), so no per-axis peak register.
//              Finalisation: one shared multiplier, one subtractor on the
//              accumulators (V, num), a 24-step square root on a 26-bit remainder,
//              and a 15-step restoring divider whose first step is the |corr| >= 1
//              test; about 275 cycles.
//              The datapath registers have no reset: the accumulators clear
//              synchronously on FCLR or while rst_ni is low, the finalisation
//              writes every register before it reads it.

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

  localparam int unsigned AW = 48;  // accumulators and the wide finalisation datapath
  localparam logic [14:0] RECIP_N = 15'd20165;  // round(2^22 / 208)

  ///////////////
  // Assembler //
  ///////////////

  logic [ 1:0] ph_q;     // position in the 3-word / 2-sample pattern
  logic [15:0] hx_q, hy_q;
  logic [11:0] rem_q;    // samples still to take from this FWIN

  logic               s_valid;
  logic signed [15:0] s_x, s_y, s_z;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      ph_q    <= '0;
      hx_q    <= '0;
      hy_q    <= '0;
      rem_q   <= '0;
      s_valid <= 1'b0;
      s_x     <= '0;
      s_y     <= '0;
      s_z     <= '0;
    end else begin
      s_valid <= 1'b0;
      if (start_i) begin
        ph_q  <= '0;
        rem_q <= n_i;
      end else if (w_valid_i) begin
        unique case (ph_q)
          2'd0: begin
            hx_q <= w_data_i[15:0];
            hy_q <= w_data_i[31:16];
            ph_q <= 2'd1;
          end
          2'd1: begin
            s_valid <= (rem_q != '0);
            {s_x, s_y, s_z} <= {hx_q, hy_q, w_data_i[15:0]};
            hx_q <= w_data_i[31:16];
            ph_q <= 2'd2;
          end
          default: begin
            s_valid <= (rem_q != '0);
            {s_x, s_y, s_z} <= {hx_q, w_data_i[15:0], w_data_i[31:16]};
            ph_q <= 2'd0;
          end
        endcase
        if (ph_q != 2'd0 && rem_q != '0) rem_q <= rem_q - 1'b1;
      end
    end
  end

  //////////////////
  // Accumulation //
  //////////////////

  // Synchronous clear of the accumulators: FCLR, or the RP held in reset
  logic clr;
  assign clr = clr_i || !rst_ni;

  logic               p_valid;
  logic        [15:0] cnt_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      p_valid <= 1'b0;
      cnt_q   <= '0;
    end else begin
      p_valid <= s_valid && !clr_i;
      if (clr_i) cnt_q <= '0;
      else if (s_valid && cnt_q != '1) cnt_q <= cnt_q + 1'b1;
    end
  end

  assign acc_idle_o = !s_valid && !p_valid;
  assign count_o    = cnt_q;

  logic signed [15:0] s_v[3];
  assign s_v[0] = s_x;
  assign s_v[1] = s_y;
  assign s_v[2] = s_z;

  // N * sample (|.| <= 208 * 32768 < 2^23); N = 208 = 128 + 64 + 16
  logic signed [23:0] s_n[3];
  for (genvar a = 0; a < 3; a++) begin : g_scale
    assign s_n[a] = (24'(s_v[a]) <<< 7) + (24'(s_v[a]) <<< 6) + (24'(s_v[a]) <<< 4);
  end

  // M stage: the six products (DSP M registers); P stage: the 48-bit sums N*Q, N*C
  logic signed [39:0]   p_q[6];    // x*Nx y*Ny z*Nz x*Ny x*Nz y*Nz
  logic signed [AW-1:0] acc_q[6];  // T_x T_y T_z NC_xy NC_xz NC_yz
  logic signed [23:0]   sum_q[3];  // |S| <= 208 * 32768 < 2^23 (saturating counts aside)
  logic signed [15:0]   mn_q[3], mx_q[3];

  always_ff @(posedge clk_i) begin
    p_q[0] <= s_x * s_n[0];
    p_q[1] <= s_y * s_n[1];
    p_q[2] <= s_z * s_n[2];
    p_q[3] <= s_x * s_n[1];
    p_q[4] <= s_x * s_n[2];
    p_q[5] <= s_y * s_n[2];
    for (int i = 0; i < 6; i++) begin
      if (clr) acc_q[i] <= '0;
      else if (p_valid) acc_q[i] <= acc_q[i] + AW'(p_q[i]);
    end
    for (int a = 0; a < 3; a++) begin
      if (clr) begin
        sum_q[a] <= '0;
        mn_q[a]  <= 16'sh7FFF;
        mx_q[a]  <= 16'sh8000;
      end else if (s_valid) begin
        sum_q[a] <= sum_q[a] + 24'(s_v[a]);
        if (s_v[a] < mn_q[a]) mn_q[a] <= s_v[a];
        if (s_v[a] > mx_q[a]) mx_q[a] <= s_v[a];
      end
    end
  end

  //////////////////
  // Finalisation //
  //////////////////

  // One state per step; a square root or a div_n returns to ret_q
  typedef enum logic [4:0] {
    F_IDLE,
    F_COPY,       // peak, min, max: feat[0..8]
    F_SQ,         // per axis: S^2
    F_SQ_W,
    F_RMS_SQRT,   // V = max(T - S^2, 0); isqrt(T)
    F_RMS_DIV,    // rms = div_n(isqrt(T))
    F_STD_SQRT,   // isqrt(V)
    F_STD_DIV,    // std = div_n(isqrt(V))
    F_MEAN_DIV,   // mean = div_n(S)
    F_AXIS_NEXT,
    F_SQRT_W,     // square root running
    F_DIVN_W,     // div_n product in flight
    F_DIVN,       // div_n: write the feature
    F_C_SS,       // per pair: S_i * S_j
    F_C_SS_W,
    F_C_RR,       // num = N * C - S_i * S_j; rootV_i * rootV_j
    F_C_RR_W,     // |num|
    F_C_TEST,     // den = 0, or divide
    F_C_DIV,      // step 0: |num| >= den (|corr| >= 1); steps 1-14: quotient bits
    F_C_WR,
    F_C_NEXT
  } fin_e;

  logic                 f_busy;
  fin_e                 f_q, ret_q;
  logic [1:0]           ax_q;         // axis (per-axis states) or pair (F_C_*)
  logic [3:0]           cpy_q;

  // Shared multiplier: operands registered, product registered (2 cycles)
  logic signed [24:0]   mul_a_q, mul_b_q;
  logic signed [49:0]   mul_p_q;

  // Operands of the axis (per-axis states) or of the pair (i, j) (F_C_*)
  logic [1:0]           ia, ib;
  always_comb begin
    if (f_q == F_C_SS || f_q == F_C_RR) begin
      ia = (ax_q == 2'd2) ? 2'd1 : 2'd0;
      ib = (ax_q == 2'd0) ? 2'd1 : 2'd2;
    end else begin
      ia = ax_q;
      ib = ax_q;
    end
  end

  // Accumulator minus product: V = T - S^2 (F_RMS_SQRT), num = N*C - S_i*S_j (F_C_RR)
  logic signed [AW-1:0] acc_sel;
  logic signed [AW:0]   acc_diff;
  assign acc_sel  = acc_q[(f_q == F_C_RR) ? 3'(ax_q) + 3'd3 : 3'(ax_q)];
  assign acc_diff = (AW+1)'(acc_sel) - (AW+1)'(mul_p_q);

  // Square root of T (acc_sel, sq_t_q) or V (v_q): n < 2^48, read two bits per
  // step from the top, root < 2^24, remainder <= 2 * root
  logic [AW-1:0]        v_q;          // V of the current axis
  logic                 sq_t_q;
  logic [24:0]          sq_rem_q;
  logic [23:0]          sq_root_q;
  logic [4:0]           sq_cnt_q;     // steps left; the next pair is n[2*cnt-1 : 2*cnt-2]
  logic [AW-1:0]        sq_n;
  logic [ 1:0]          sq_pair;
  logic [26:0]          sq_rem4, sq_diff;
  assign sq_n    = sq_t_q ? acc_sel : v_q;
  assign sq_pair = sq_n[{sq_cnt_q - 5'd1, 1'b0} +: 2];
  assign sq_rem4 = {sq_rem_q, sq_pair};
  assign sq_diff = sq_rem4 - {1'b0, sq_root_q, 2'b01};
  logic [23:0]          rootv_q[3];

  // div_n: (|v| * RECIP_N + 2^21) >> 22 with the sign of v (|v| < 2^24)
  logic                 dneg_q;
  logic [4:0]           fidx_q;
  logic signed [23:0]   sum_a;
  logic        [23:0]   sum_mag;
  logic        [17:0]   dn_mag;
  assign sum_a   = sum_q[ia];
  assign sum_mag = ($unsigned(sum_a) ^ {24{sum_a[23]}}) + 24'(sum_a[23]);
  assign dn_mag  = (mul_p_q[38:21] + 18'd1) >> 1;

  // Correlation: |num| over den, restoring, one bit per cycle
  logic                 nneg_q;       // sign of num
  logic signed [AW-1:0] num_q;
  logic [AW-1:0]        anum_q, den_q, drem_q;
  logic                 din_q;        // bit shifted into the remainder (step 0 only)
  logic [13:0]          quo_q;
  logic [3:0]           dstep_q;
  logic [AW-1:0]        drem2;
  logic [AW:0]          ddiff;
  logic                 dbit;
  assign drem2 = {drem_q[AW-2:0], din_q};
  assign ddiff = {1'b0, drem2} - {1'b0, den_q};
  assign dbit  = !ddiff[AW];

  // Feature written next: peak, min or max (F_COPY), else a magnitude and sign
  // (div_n; corr 0, clamped or quotient), cast to int16
  logic [15:0]          res_mag;
  logic                 res_neg;
  always_comb begin
    unique case (f_q)
      F_DIVN:  begin res_mag = dn_mag[15:0];        res_neg = dneg_q; end
      F_C_DIV: begin res_mag = 16'd16384;           res_neg = nneg_q; end
      F_C_WR:  begin res_mag = 16'({2'b0, quo_q});  res_neg = nneg_q; end
      default: begin res_mag = '0;                  res_neg = 1'b0;   end
    endcase
  end

  // Peak, min or max feature cpy_q (0..8)
  logic [1:0]           cax;
  logic signed [15:0]   mn_c, mx_c;
  logic signed [16:0]   nmn_c;
  logic [15:0]          cpy_val;
  always_comb begin
    unique case (cpy_q)
      4'd0, 4'd3, 4'd6: cax = 2'd0;
      4'd1, 4'd4, 4'd7: cax = 2'd1;
      default:          cax = 2'd2;
    endcase
    mn_c  = mn_q[cax];
    mx_c  = mx_q[cax];
    nmn_c = -17'(mn_c);
    if (cpy_q < 4'd3)      cpy_val = (17'(mx_c) > nmn_c) ? mx_c : nmn_c[15:0];
    else if (cpy_q < 4'd6) cpy_val = mn_c;
    else                   cpy_val = mx_c;
  end

  // Control (reset)
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      f_q       <= F_IDLE;
      feat_we_o <= 1'b0;
    end else begin
      feat_we_o <= 1'b0;
      unique case (f_q)
        F_IDLE:      if (fin_start_i) f_q <= F_COPY;
        F_COPY: begin
          feat_we_o <= 1'b1;
          if (cpy_q == 4'd8) f_q <= F_SQ;
        end
        F_SQ:        f_q <= F_SQ_W;
        F_SQ_W:      f_q <= F_RMS_SQRT;
        F_RMS_SQRT:  f_q <= F_SQRT_W;
        F_RMS_DIV:   f_q <= F_DIVN_W;
        F_STD_SQRT:  f_q <= F_SQRT_W;
        F_STD_DIV:   f_q <= F_DIVN_W;
        F_MEAN_DIV:  f_q <= F_DIVN_W;
        F_AXIS_NEXT: f_q <= (ax_q == 2'd2) ? F_C_SS : F_SQ;
        F_SQRT_W:    if (sq_cnt_q == '0) f_q <= ret_q;
        F_DIVN_W:    f_q <= F_DIVN;
        F_DIVN: begin
          feat_we_o <= 1'b1;
          f_q       <= ret_q;
        end
        F_C_SS:      f_q <= F_C_SS_W;
        F_C_SS_W:    f_q <= F_C_RR;
        F_C_RR:      f_q <= F_C_RR_W;
        F_C_RR_W:    f_q <= F_C_TEST;
        F_C_TEST: begin
          if (mul_p_q == '0) begin
            feat_we_o <= 1'b1;
            f_q       <= F_C_NEXT;
          end else begin
            f_q <= F_C_DIV;
          end
        end
        F_C_DIV: begin
          if (dstep_q == 4'd0 && dbit) begin
            feat_we_o <= 1'b1;
            f_q       <= F_C_NEXT;
          end else if (dstep_q == 4'd14) begin
            f_q <= F_C_WR;
          end
        end
        F_C_WR: begin
          feat_we_o <= 1'b1;
          f_q       <= F_C_NEXT;
        end
        F_C_NEXT:    f_q <= (ax_q == 2'd2) ? F_IDLE : F_C_SS;
        default:     f_q <= F_IDLE;
      endcase
    end
  end

  assign f_busy     = (f_q != F_IDLE);
  assign fin_busy_o = f_busy;

  // Datapath (no reset)
  always_ff @(posedge clk_i) begin
    mul_p_q    <= mul_a_q * mul_b_q;
    feat_idx_o <= (f_q == F_COPY) ? 5'(cpy_q) : fidx_q;
    feat_val_o <= (f_q == F_COPY) ? cpy_val : (res_neg ? -res_mag : res_mag);

    // Square root: one result bit per cycle
    if (sq_cnt_q != '0) begin
      if (!sq_diff[26]) begin
        sq_rem_q  <= sq_diff[24:0];
        sq_root_q <= {sq_root_q[22:0], 1'b1};
      end else begin
        sq_rem_q  <= sq_rem4[24:0];
        sq_root_q <= {sq_root_q[22:0], 1'b0};
      end
      sq_cnt_q <= sq_cnt_q - 1'b1;
    end

    unique case (f_q)
      F_IDLE: begin
        cpy_q    <= '0;
        ax_q     <= '0;
        sq_cnt_q <= '0;
      end

      F_COPY: cpy_q <= cpy_q + 1'b1;

      F_SQ: begin
        mul_a_q <= 25'(sum_a);
        mul_b_q <= 25'(sum_a);
      end

      F_RMS_SQRT: begin
        // mul_p_q = S^2, acc_sel = T
        v_q       <= acc_diff[AW] ? '0 : acc_diff[AW-1:0];
        sq_t_q    <= 1'b1;
        sq_rem_q  <= '0;
        sq_root_q <= '0;
        sq_cnt_q  <= 5'd24;
        ret_q     <= F_RMS_DIV;
      end

      F_RMS_DIV: begin
        mul_a_q <= 25'(sq_root_q);
        mul_b_q <= 25'(RECIP_N);
        dneg_q  <= 1'b0;
        fidx_q  <= 5'(9 + ax_q);
        ret_q   <= F_STD_SQRT;
      end

      F_STD_SQRT: begin
        sq_t_q    <= 1'b0;
        sq_rem_q  <= '0;
        sq_root_q <= '0;
        sq_cnt_q  <= 5'd24;
        ret_q     <= F_STD_DIV;
      end

      F_STD_DIV: begin
        rootv_q[ax_q] <= sq_root_q;
        mul_a_q       <= 25'(sq_root_q);
        mul_b_q       <= 25'(RECIP_N);
        dneg_q        <= 1'b0;
        fidx_q        <= 5'(15 + ax_q);
        ret_q         <= F_MEAN_DIV;
      end

      F_MEAN_DIV: begin
        mul_a_q <= 25'(sum_mag);
        mul_b_q <= 25'(RECIP_N);
        dneg_q  <= sum_a[23];
        fidx_q  <= 5'(12 + ax_q);
        ret_q   <= F_AXIS_NEXT;
      end

      F_AXIS_NEXT: ax_q <= (ax_q == 2'd2) ? 2'd0 : ax_q + 1'b1;

      F_C_SS: begin
        mul_a_q <= 25'(sum_q[ia]);
        mul_b_q <= 25'(sum_q[ib]);
      end

      F_C_RR: begin
        // mul_p_q = S_i * S_j, acc_sel = N * C
        num_q   <= acc_diff[AW-1:0];
        mul_a_q <= 25'(rootv_q[ia]);
        mul_b_q <= 25'(rootv_q[ib]);
      end

      F_C_RR_W: begin
        fidx_q <= 5'(18 + ax_q);
        nneg_q <= num_q[AW-1];
        anum_q <= ($unsigned(num_q) ^ {AW{num_q[AW-1]}}) + AW'(num_q[AW-1]);
      end

      F_C_TEST: begin
        // mul_p_q = den; step 0 of the divider compares |num| itself with den
        den_q      <= AW'(mul_p_q);
        drem_q     <= anum_q >> 1;
        din_q      <= anum_q[0];
        quo_q      <= '0;
        dstep_q    <= '0;
      end

      F_C_DIV: begin
        // drem < den after step 0: 14 bits of floor(|num| << 14 / den)
        drem_q     <= dbit ? ddiff[AW-1:0] : drem2;
        din_q      <= 1'b0;
        quo_q      <= {quo_q[12:0], dbit};
        dstep_q    <= dstep_q + 1'b1;
      end

      F_C_NEXT: ax_q <= (ax_q == 2'd2) ? 2'd0 : ax_q + 1'b1;

      default: ;
    endcase
  end

endmodule
