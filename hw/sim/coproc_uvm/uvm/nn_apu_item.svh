// Description: One APU transaction: the request (op, a, b), the idle cycles
//              before it, and what came back (result, latency). The constraints
//              give random traffic the shape of a firmware's: mostly legal ops
//              with legal arguments, some bad arguments and unsupported ops.

class nn_apu_item extends uvm_sequence_item;

  rand bit [ 5:0] op;
  rand bit [31:0] a;
  rand bit [31:0] b;
  rand int unsigned idle;  // cycles between the previous answer and this request

  // Filled by the driver (sequence's copy) and the monitor (observed copy)
  logic [31:0] result;
  int unsigned latency;  // cycles from acceptance to rvalid

  `uvm_object_utils_begin(nn_apu_item)
    `uvm_field_int(op, UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(a, UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(b, UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(result, UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(latency, UVM_ALL_ON | UVM_DEC)
  `uvm_object_utils_end

  constraint c_idle {idle dist {0 := 6, [1 : 4] := 3, [5 : 20] := 1};}

  constraint c_op {
    op dist {
      NN_OP_INFO := 2,
      NN_OP_WRF2 := 4,
      NN_OP_RUN := 2,
      NN_OP_STAT := 1,
      NN_OP_WAIT := 2,
      NN_OP_RDO := 4,
      NN_OP_FCLR := 1,
      NN_OP_FFIN := 1,
      [6'h06 : 6'h0F] :/ 1,
      [6'h13 : 6'h3F] :/ 1
    };
  }

  // No FWIN and only RUN 0, 0: random traffic stays off NNMEM
  constraint c_args {
    if (op == NN_OP_INFO) {
      a dist {[0 : 4] :/ 4, [5 : 15] :/ 1, [16 : 16 + N_LAYERS] :/ 3, [32 : 32'hFFFF_FFFF] :/ 1};
    }
    if (op == NN_OP_WRF2) {a inside {[0 : 12]};}
    if (op == NN_OP_RDO) {
      a dist {[0 : 20] :/ 4, [21 : 62] :/ 1, 63 := 1, [64 : 84] :/ 3, [85 : 100] :/ 1};
    }
    if (op == NN_OP_FFIN) {a inside {0, 1}; b == 0;}
    if (op inside {NN_OP_RUN, NN_OP_STAT, NN_OP_WAIT, NN_OP_FCLR}) {a == 0; b == 0;}
  }

  function new(string name = "nn_apu_item");
    super.new(name);
  endfunction

  function string convert2string();
    return $sformatf("op 0x%02x a 0x%08x b 0x%08x -> 0x%08x (%0d cycles)", op, a, b, result,
                     latency);
  endfunction

endclass
