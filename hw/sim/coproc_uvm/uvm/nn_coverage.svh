// Description: Functional coverage of the observed transactions: which ops ran,
//              which kinds of answer they got (the op x answer cross is the
//              interesting part), and how long the answers took.

class nn_coverage extends uvm_subscriber #(nn_apu_item);
  `uvm_component_utils(nn_coverage)

  protected nn_apu_item tr;

  covergroup cg_apu;
    option.per_instance = 1;

    cp_op: coverpoint tr.op {
      bins info = {NN_OP_INFO};
      bins wrf2 = {NN_OP_WRF2};
      bins run = {NN_OP_RUN};
      bins stat = {NN_OP_STAT};
      bins wait_ = {NN_OP_WAIT};
      bins rdo = {NN_OP_RDO};
      bins fclr = {NN_OP_FCLR};
      bins ffin = {NN_OP_FFIN};
      bins unsupported = {[6'h06 : 6'h0F], [6'h13 : 6'h3F]};
    }

    cp_answer: coverpoint tr.result {
      bins ok = {[32'h0 : 32'h7FFF_FFFF]};
      bins err_arg = {NN_ERR_ARG};
      bins err_unsupported = {NN_ERR_UNSUPPORTED};
      illegal_bins err_timeout = {NN_ERR_TIMEOUT};
      illegal_bins err_no_rm = {NN_ERR_NO_RM};
    }

    cp_latency: coverpoint tr.latency {
      bins shim = {1};  // answered by the shim (INFO 0)
      bins rm = {[2 : 8]};
      bins job = {[9 : $]};  // WAIT on a running job
    }

    // ok/error per op; combinations the RM cannot produce are excluded
    x_op_answer: cross cp_op, cp_answer {
      ignore_bins no_unsup = binsof (cp_answer.err_unsupported) && !binsof (cp_op.unsupported);
      ignore_bins unsup_only = binsof (cp_op.unsupported) && !binsof (cp_answer.err_unsupported);
      ignore_bins stat_ok = binsof (cp_op.stat) && binsof (cp_answer.err_arg);
      ignore_bins ffin_err = binsof (cp_op.ffin) && binsof (cp_answer.ok);
    }
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    cg_apu = new();
  endfunction

  function void write(nn_apu_item t);
    tr = t;
    cg_apu.sample();
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COV", $sformatf("APU coverage %.1f%% (op %.1f%%, answer %.1f%%, op x answer %.1f%%)",
                               cg_apu.get_inst_coverage(), cg_apu.cp_op.get_inst_coverage(),
                               cg_apu.cp_answer.get_inst_coverage(),
                               cg_apu.x_op_answer.get_inst_coverage()), UVM_NONE)
  endfunction

endclass
