// Description: Sequences. They only generate stimulus; whether the answers are
//              right is the scoreboard's business.
//
//              nn_base_seq   op(): one directed transaction
//              nn_info_seq   every INFO selector, a few bad ones, an unsupported op
//              nn_infer_seq  one inference on a golden vector: WRF2 x 11, RUN,
//                            WAIT, RDO of every recon value, the score and the
//                            features
//              nn_rand_seq   constrained-random transactions, with inferences on
//                            golden vectors in between

class nn_base_seq extends uvm_sequence #(nn_apu_item);
  `uvm_object_utils(nn_base_seq)

  function new(string name = "nn_base_seq");
    super.new(name);
  endfunction

  protected task op(bit [5:0] op_, bit [31:0] a_ = 0, bit [31:0] b_ = 0);
    req = nn_apu_item::type_id::create("req");
    start_item(req);
    req.op   = op_;
    req.a    = a_;
    req.b    = b_;
    req.idle = $urandom_range(0, 2);
    finish_item(req);
  endtask

endclass

class nn_info_seq extends nn_base_seq;
  `uvm_object_utils(nn_info_seq)

  function new(string name = "nn_info_seq");
    super.new(name);
  endfunction

  task body();
    for (int s = 0; s <= 4; s++) op(NN_OP_INFO, s);
    for (int i = 0; i <= N_LAYERS; i++) op(NN_OP_INFO, NN_INFO_LAYER + i);
    op(NN_OP_INFO, 7);
    op(NN_OP_INFO, 32'hFFFF_FFFF);
    op(6'h20);
    op(NN_OP_RDO, 40);
  endtask

endclass

class nn_infer_seq extends nn_base_seq;
  `uvm_object_utils(nn_infer_seq)

  rand int unsigned vec_idx;
  nn_golden golden;

  function new(string name = "nn_infer_seq");
    super.new(name);
  endfunction

  task pre_body();
    if (golden == null && !uvm_config_db#(nn_golden)::get(m_sequencer, "", "golden", golden))
      `uvm_fatal("NOGOLDEN", "no nn_golden in the config db")
    if (vec_idx >= golden.vecs.size()) vec_idx = vec_idx % golden.vecs.size();
  endtask

  task body();
    nn_golden::vec_t v = golden.vecs[vec_idx];
    `uvm_info("SEQ", $sformatf("inference on golden vector %0d (%s)", vec_idx, v.kind), UVM_MEDIUM)
    for (int k = 0; k < (N_FEAT + 1) / 2; k++)
      op(NN_OP_WRF2, k, {(2 * k + 1 < N_FEAT) ? 16'(v.feat[2*k+1]) : 16'd0, 16'(v.feat[2*k])});
    op(NN_OP_RUN);
    op(NN_OP_WAIT);
    for (int i = 0; i < N_FEAT; i++) op(NN_OP_RDO, i);
    op(NN_OP_RDO, 63);
    for (int i = 0; i < N_FEAT; i++) op(NN_OP_RDO, 64 + i);
    op(NN_OP_STAT);
  endtask

endclass

class nn_rand_seq extends nn_base_seq;
  `uvm_object_utils(nn_rand_seq)

  rand int unsigned n_items;
  constraint c_n {soft n_items inside {[100 : 500]};}  // a test's inline constraint wins

  function new(string name = "nn_rand_seq");
    super.new(name);
  endfunction

  task body();
    nn_infer_seq infer;
    for (int i = 0; i < n_items; i++) begin
      randcase
        1: begin
          infer = nn_infer_seq::type_id::create("infer");
          if (!infer.randomize()) `uvm_fatal("RAND", "nn_infer_seq")
          infer.start(m_sequencer, this);
        end
        20: begin
          req = nn_apu_item::type_id::create("req");
          start_item(req);
          if (!req.randomize()) `uvm_fatal("RAND", "nn_apu_item")
          finish_item(req);
        end
      endcase
    end
  endtask

endclass
