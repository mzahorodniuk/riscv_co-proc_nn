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
//              read per cycle. Six 16x16 MACs (Q and C, 48-bit) map to DSPs.
//              Finalisation: one shared multiplier, one digit-recurrence square
//              root (24 steps) and one 14-step restoring divider; about 270 cycles.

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

  localparam int unsigned AW = 48;  // accumulators and the finalisation datapath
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

  // P stage: the six products (DSP M registers), then the 48-bit accumulators
  logic               p_valid;
  logic signed [31:0] p_q[6];  // xx yy zz xy xz yz
  logic signed [AW-1:0] acc_q[6];
  logic signed [31:0] sum_q[3];
  logic signed [15:0] mn_q[3], mx_q[3];
  logic        [16:0] pk_q[3];  // |x| up to 32768
  logic        [15:0] cnt_q;

  logic signed [15:0] s_v[3];
  assign s_v[0] = s_x;
  assign s_v[1] = s_y;
  assign s_v[2] = s_z;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      p_valid <= 1'b0;
      cnt_q   <= '0;
      for (int i = 0; i < 6; i++) begin
        p_q[i]   <= '0;
        acc_q[i] <= '0;
      end
      for (int a = 0; a < 3; a++) begin
        sum_q[a] <= '0;
        mn_q[a]  <= 16'sh7FFF;
        mx_q[a]  <= 16'sh8000;
        pk_q[a]  <= '0;
      end
    end else begin
      p_valid <= s_valid && !clr_i;
      p_q[0]  <= s_x * s_x;
      p_q[1]  <= s_y * s_y;
      p_q[2]  <= s_z * s_z;
      p_q[3]  <= s_x * s_y;
      p_q[4]  <= s_x * s_z;
      p_q[5]  <= s_y * s_z;
      if (clr_i) begin
        cnt_q <= '0;
        for (int i = 0; i < 6; i++) acc_q[i] <= '0;
        for (int a = 0; a < 3; a++) begin
          sum_q[a] <= '0;
          mn_q[a]  <= 16'sh7FFF;
          mx_q[a]  <= 16'sh8000;
          pk_q[a]  <= '0;
        end
      end else begin
        if (p_valid)
          for (int i = 0; i < 6; i++) acc_q[i] <= acc_q[i] + AW'(p_q[i]);
        if (s_valid) begin
          if (cnt_q != '1) cnt_q <= cnt_q + 1'b1;
          for (int a = 0; a < 3; a++) begin
            sum_q[a] <= sum_q[a] + 32'(s_v[a]);
            if (s_v[a] < mn_q[a]) mn_q[a] <= s_v[a];
            if (s_v[a] > mx_q[a]) mx_q[a] <= s_v[a];
            if (17'(s_v[a] < 0 ? -32'(s_v[a]) : 32'(s_v[a])) > pk_q[a])
              pk_q[a] <= 17'(s_v[a] < 0 ? -32'(s_v[a]) : 32'(s_v[a]));
          end
        end
      end
    end
  end

  assign acc_idle_o = !s_valid && !p_valid;
  assign count_o    = cnt_q;

  //////////////////
  // Finalisation //
  //////////////////

  // Shared multiplier: operands registered, product registered (2 cycles)
  logic signed [24:0] mul_a_q, mul_b_q;
  logic signed [49:0] mul_p_q;

  // Square root: n < 2^47, root < 2^24, one result bit per cycle
  logic [AW-1:0] sq_n_q, sq_res_q, sq_bit_q;
  logic          sq_busy;
  logic [AW-1:0] sq_try;
  assign sq_try  = sq_res_q + sq_bit_q;
  assign sq_busy = (sq_bit_q != '0);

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
    F_C_RR_W,
    F_C_TEST,     // den = 0, |corr| >= 1, or divide
    F_C_DIV,
    F_C_WR,
    F_C_NEXT
  } fin_e;

  fin_e                 f_q, ret_q;
  logic [1:0]           ax_q;         // axis (per-axis states) or pair (F_C_*)
  logic [4:0]           cpy_q;
  logic [AW-1:0]        t_q, v_q;
  logic [23:0]          rootv_q[3];
  logic                 dneg_q;       // div_n: sign of the operand
  logic [4:0]           fidx_q;       // div_n: feature index
  logic signed [AW-1:0] num_q;
  logic [AW-1:0]        anum_q, den_q, drem_q;
  logic [13:0]          quo_q;
  logic [3:0]           dstep_q;

  // Axis and pair operands
  logic [AW-1:0]        t_ax;      // N * Q of axis ax_q
  logic signed [AW-1:0] c_pair;    // C of pair ax_q
  logic signed [AW-1:0] nc_pair;   // N * C of pair ax_q
  logic [1:0]           pi, pj;    // pair (i, j)

  always_comb begin
    unique case (ax_q)
      2'd0:    begin pi = 2'd0; pj = 2'd1; c_pair = acc_q[3]; end
      2'd1:    begin pi = 2'd0; pj = 2'd2; c_pair = acc_q[4]; end
      default: begin pi = 2'd1; pj = 2'd2; c_pair = acc_q[5]; end
    endcase
    // N = 208 = 128 + 64 + 16
    t_ax    = (acc_q[3'(ax_q)] <<< 7) + (acc_q[3'(ax_q)] <<< 6) + (acc_q[3'(ax_q)] <<< 4);
    nc_pair = (c_pair <<< 7) + (c_pair <<< 6) + (c_pair <<< 4);
  end

  // div_n result: (|v| * RECIP_N + 2^21) >> 22 with the sign of v
  logic [49:0] dn_mag;
  logic [15:0] dn_val;
  assign dn_mag = ($unsigned(mul_p_q) + 50'd2097152) >> 22;
  assign dn_val = dneg_q ? 16'(-dn_mag) : 16'(dn_mag);

  // Peak, min or max feature cpy_q (0..8)
  logic [15:0] cpy_val;
  always_comb begin
    if (cpy_q < 5'd3)      cpy_val = pk_q[cpy_q[1:0]][15:0];
    else if (cpy_q < 5'd6) cpy_val = mn_q[2'(cpy_q - 5'd3)];
    else                   cpy_val = mx_q[2'(cpy_q - 5'd6)];
  end

  // Operand of the div_n started in this state (|v| < 2^24)
  logic signed [AW-1:0] dn_v;
  always_comb begin
    unique case (f_q)
      F_MEAN_DIV: dn_v = AW'(sum_q[ax_q]);
      default:    dn_v = $signed(sq_res_q);   // rms, std: a square root
    endcase
  end

  // Last quotient bit of the divider
  logic [AW-1:0] drem2;
  logic          dbit;
  assign drem2 = drem_q << 1;
  assign dbit  = (drem2 >= den_q);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      f_q      <= F_IDLE;
      ret_q    <= F_IDLE;
      ax_q     <= '0;
      cpy_q    <= '0;
      t_q      <= '0;
      v_q      <= '0;
      dneg_q   <= 1'b0;
      fidx_q   <= '0;
      num_q    <= '0;
      anum_q   <= '0;
      den_q    <= '0;
      drem_q   <= '0;
      quo_q    <= '0;
      dstep_q  <= '0;
      mul_a_q  <= '0;
      mul_b_q  <= '0;
      mul_p_q  <= '0;
      sq_n_q   <= '0;
      sq_res_q <= '0;
      sq_bit_q <= '0;
      for (int a = 0; a < 3; a++) rootv_q[a] <= '0;
      feat_we_o  <= 1'b0;
      feat_idx_o <= '0;
      feat_val_o <= '0;
    end else begin
      mul_p_q   <= mul_a_q * mul_b_q;
      feat_we_o <= 1'b0;

      // Square root: one result bit per cycle
      if (sq_busy) begin
        if (sq_n_q >= sq_try) begin
          sq_n_q   <= sq_n_q - sq_try;
          sq_res_q <= (sq_res_q >> 1) + sq_bit_q;
        end else begin
          sq_res_q <= sq_res_q >> 1;
        end
        sq_bit_q <= sq_bit_q >> 2;
      end

      // Start a div_n of dn_v
      if (f_q == F_RMS_DIV || f_q == F_STD_DIV || f_q == F_MEAN_DIV) begin
        mul_a_q <= 25'(dn_v < 0 ? -dn_v : dn_v);
        mul_b_q <= 25'(RECIP_N);
        dneg_q  <= (dn_v < 0);
      end

      unique case (f_q)
        F_IDLE: begin
          if (fin_start_i) begin
            cpy_q <= '0;
            ax_q  <= '0;
            f_q   <= F_COPY;
          end
        end

        F_COPY: begin
          feat_we_o  <= 1'b1;
          feat_idx_o <= cpy_q;
          feat_val_o <= cpy_val;
          if (cpy_q == 5'd8) f_q <= F_SQ;
          else cpy_q <= cpy_q + 1'b1;
        end

        F_SQ: begin
          mul_a_q <= 25'(sum_q[ax_q]);
          mul_b_q <= 25'(sum_q[ax_q]);
          t_q     <= t_ax;
          f_q     <= F_SQ_W;
        end

        F_SQ_W: f_q <= F_RMS_SQRT;

        F_RMS_SQRT: begin
          // mul_p_q = S^2 (< 2^46)
          v_q      <= (t_q < AW'(mul_p_q)) ? '0 : t_q - AW'(mul_p_q);
          sq_n_q   <= t_q;
          sq_res_q <= '0;
          sq_bit_q <= AW'(1) << 46;
          ret_q    <= F_RMS_DIV;
          f_q      <= F_SQRT_W;
        end

        F_RMS_DIV: begin
          fidx_q <= 5'(9 + ax_q);
          ret_q  <= F_STD_SQRT;
          f_q    <= F_DIVN_W;
        end

        F_STD_SQRT: begin
          sq_n_q   <= v_q;
          sq_res_q <= '0;
          sq_bit_q <= AW'(1) << 46;
          ret_q    <= F_STD_DIV;
          f_q      <= F_SQRT_W;
        end

        F_STD_DIV: begin
          rootv_q[ax_q] <= sq_res_q[23:0];
          fidx_q        <= 5'(15 + ax_q);
          ret_q         <= F_MEAN_DIV;
          f_q           <= F_DIVN_W;
        end

        F_MEAN_DIV: begin
          fidx_q <= 5'(12 + ax_q);
          ret_q  <= F_AXIS_NEXT;
          f_q    <= F_DIVN_W;
        end

        F_AXIS_NEXT: begin
          if (ax_q == 2'd2) begin
            ax_q <= '0;
            f_q  <= F_C_SS;
          end else begin
            ax_q <= ax_q + 1'b1;
            f_q  <= F_SQ;
          end
        end

        F_SQRT_W: if (!sq_busy) f_q <= ret_q;

        F_DIVN_W: f_q <= F_DIVN;

        F_DIVN: begin
          feat_we_o  <= 1'b1;
          feat_idx_o <= fidx_q;
          feat_val_o <= dn_val;
          f_q        <= ret_q;
        end

        F_C_SS: begin
          mul_a_q <= 25'(sum_q[pi]);
          mul_b_q <= 25'(sum_q[pj]);
          f_q     <= F_C_SS_W;
        end

        F_C_SS_W: f_q <= F_C_RR;

        F_C_RR: begin
          num_q   <= nc_pair - AW'(mul_p_q);
          mul_a_q <= 25'(rootv_q[pi]);
          mul_b_q <= 25'(rootv_q[pj]);
          f_q     <= F_C_RR_W;
        end

        F_C_RR_W: begin
          anum_q <= (num_q < 0) ? AW'(-num_q) : AW'(num_q);
          f_q    <= F_C_TEST;
        end

        F_C_TEST: begin
          // mul_p_q = den
          den_q   <= AW'(mul_p_q);
          drem_q  <= anum_q;
          quo_q   <= '0;
          dstep_q <= '0;
          if (mul_p_q == '0) begin
            feat_we_o  <= 1'b1;
            feat_idx_o <= 5'(18 + ax_q);
            feat_val_o <= '0;
            f_q        <= F_C_NEXT;
          end else if (anum_q >= AW'(mul_p_q)) begin
            // |num| >= den: |corr| >= 1, clamped
            feat_we_o  <= 1'b1;
            feat_idx_o <= 5'(18 + ax_q);
            feat_val_o <= (num_q < 0) ? -16'sd16384 : 16'sd16384;
            f_q        <= F_C_NEXT;
          end else begin
            f_q <= F_C_DIV;
          end
        end

        F_C_DIV: begin
          // drem < den: one quotient bit per cycle, 14 bits of floor(|num| << 14 / den)
          drem_q  <= dbit ? drem2 - den_q : drem2;
          quo_q   <= {quo_q[12:0], dbit};
          dstep_q <= dstep_q + 1'b1;
          if (dstep_q == 4'd13) f_q <= F_C_WR;
        end

        F_C_WR: begin
          feat_we_o  <= 1'b1;
          feat_idx_o <= 5'(18 + ax_q);
          feat_val_o <= (num_q < 0) ? -16'({2'b0, quo_q}) : 16'({2'b0, quo_q});
          f_q        <= F_C_NEXT;
        end

        F_C_NEXT: begin
          if (ax_q == 2'd2) begin
            ax_q <= '0;
            f_q  <= F_IDLE;
          end else begin
            ax_q <= ax_q + 1'b1;
            f_q  <= F_C_SS;
          end
        end

        default: f_q <= F_IDLE;
      endcase
    end
  end

  assign fin_busy_o = (f_q != F_IDLE);

endmodule
