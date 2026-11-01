// Description: Reference model and checker. It keeps the RM's architectural
//              state (feature registers, last run's outputs, whether a job may
//              still run) from the observed transactions, predicts each answer
//              and compares it with the one the DUT gave.
//
//              The model has no notion of time, so while a RUN may still be in
//              progress (accepted, no WAIT answered yet) answers that depend on
//              busy are ambiguous: either is accepted, and the observed one is
//              used to update the state. Outputs of a run on features that are
//              not in the golden set are not checked.

class nn_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(nn_scoreboard)

  uvm_analysis_imp #(nn_apu_item, nn_scoreboard) item_imp;
  nn_golden golden;

  // Model state (all zero after reset, like nn_rp)
  protected shortint        feat     [N_FEAT];
  protected bit             ran;         // a RUN was accepted since reset
  protected bit             maybe_busy;  // a RUN was accepted and no WAIT has answered yet
  protected bit             out_known;   // recon/score of the last run are known
  protected nn_golden::vec_t out;

  int unsigned n_checked, n_ambiguous, n_unchecked, n_fail, n_runs, n_runs_known;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    item_imp = new("item_imp", this);
    if (!uvm_config_db#(nn_golden)::get(this, "", "golden", golden))
      `uvm_fatal("NOGOLDEN", "no nn_golden in the config db")
    out_known = 1;  // reset: recon and score are 0
  endfunction

  // Expected answer of INFO (the shim answers selector 0)
  protected function logic [31:0] info(logic [31:0] sel);
    case (sel)
      NN_INFO_SHIM:  return {NN_SHIM_MAGIC, NN_SHIM_VERSION, 8'b0000_0010};
      NN_INFO_RM_ID: return RM_ID;
      NN_INFO_CRC:   return WEIGHT_CRC;
      NN_INFO_CAPS:  return {8'b0, 8'(N_MAC), 8'b0, 8'h03};
      NN_INFO_SHAPE: return {8'(N_LAYERS), 8'(LAT_LAYER), 8'(N_LAT), 8'(MAX_W)};
      default:
      for (int i = 0; i < N_LAYERS; i++)
        if (sel == NN_INFO_LAYER + i)
          return {LAYER_RELU[i], 15'b0, 8'(LAYER_N_IN[i]), 8'(LAYER_N_OUT[i])};
    endcase
    return NN_ERR_ARG;
  endfunction

  protected function void expect_eq(nn_apu_item t, logic [31:0] exp, string what = "");
    n_checked++;
    if (t.result !== exp) begin
      n_fail++;
      `uvm_error("SB", $sformatf("%s%s: expected 0x%08x", what, t.convert2string(), exp))
    end
  endfunction

  protected function void expect_either(nn_apu_item t, logic [31:0] e0, logic [31:0] e1);
    n_ambiguous++;
    if (t.result !== e0 && t.result !== e1) begin
      n_fail++;
      `uvm_error("SB", $sformatf("%s: expected 0x%08x or 0x%08x", t.convert2string(), e0, e1))
    end
  endfunction

  protected function void start_run();
    ran        = 1;
    maybe_busy = 1;
    out_known  = golden.lookup(feat, out);
    n_runs++;
    if (out_known) n_runs_known++;
  endfunction

  function void write(nn_apu_item t);
    `uvm_info("SB", t.convert2string(), UVM_HIGH)
    case (t.op)
      NN_OP_INFO: expect_eq(t, info(t.a));

      NN_OP_WRF2: begin
        if (t.a >= (N_FEAT + 1) / 2) expect_eq(t, NN_ERR_ARG);
        else begin
          if (maybe_busy) expect_either(t, 0, NN_ERR_ARG);
          else expect_eq(t, 0);
          if (t.result == 0) begin
            feat[2*t.a] = shortint'(t.b[15:0]);
            if (2 * t.a + 1 < N_FEAT) feat[2*t.a+1] = shortint'(t.b[31:16]);
          end
        end
      end

      NN_OP_RUN: begin
        if (maybe_busy) expect_either(t, 0, NN_ERR_ARG);
        else expect_eq(t, 0);
        if (t.result == 0) start_run();
      end

      NN_OP_STAT: begin
        // {1'b0, cycles[22:0], 6'b0, done, busy}
        n_checked++;
        if (t.result[31] !== 1'b0 || t.result[7:2] !== '0 ||
            (!maybe_busy && t.result[1:0] !== {ran, 1'b0}) ||
            (maybe_busy && t.result[1:0] === 2'b00)) begin
          n_fail++;
          `uvm_error("SB", $sformatf("%s: bad STAT (ran %0d, maybe busy %0d)",
                                     t.convert2string(), ran, maybe_busy))
        end
      end

      NN_OP_WAIT: begin
        if (!ran) expect_eq(t, NN_ERR_ARG);
        else if (out_known) expect_eq(t, 32'(out.score), "score: ");
        else n_unchecked++;
        maybe_busy = 0;
      end

      NN_OP_RDO: begin
        if (t.a >= 64 && t.a < 64 + N_FEAT) expect_eq(t, 32'(feat[t.a-64]));
        else if (t.a < N_FEAT || t.a == 63) begin
          if (maybe_busy || !out_known) n_unchecked++;
          else if (t.a == 63) expect_eq(t, 32'(out.score), "score: ");
          else expect_eq(t, 32'(out.recon[t.a]), $sformatf("recon[%0d]: ", t.a));
        end else expect_eq(t, NN_ERR_ARG);
      end

      NN_OP_FCLR: begin
        if (maybe_busy) expect_either(t, 0, NN_ERR_ARG);
        else expect_eq(t, 0);
      end

      // Random traffic issues no FWIN: never 208 samples
      NN_OP_FFIN: expect_eq(t, NN_ERR_ARG);

      NN_OP_FWIN: `uvm_error("SB", "FWIN is not modelled")

      default: expect_eq(t, NN_ERR_UNSUPPORTED);
    endcase
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB", $sformatf({"%0d answers checked exactly, %0d ambiguous (busy) accepted, ",
                               "%0d not checked; %0d runs, %0d on golden features; %0d failures"},
                              n_checked, n_ambiguous, n_unchecked, n_runs, n_runs_known, n_fail),
              UVM_NONE)
    if (n_checked == 0) `uvm_error("SB", "nothing was checked")
  endfunction

endclass
