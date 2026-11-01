// Description: Sequencer, driver and monitor of the APU port. Passive (monitor
//              only) when the port is driven by something else, such as a real
//              core in a SoC bench.

typedef uvm_sequencer#(nn_apu_item) nn_apu_sequencer;

class nn_apu_agent extends uvm_agent;
  `uvm_component_utils(nn_apu_agent)

  nn_apu_sequencer sqr;
  nn_apu_driver    drv;
  nn_apu_monitor   mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    mon = nn_apu_monitor::type_id::create("mon", this);
    if (get_is_active() == UVM_ACTIVE) begin
      sqr = nn_apu_sequencer::type_id::create("sqr", this);
      drv = nn_apu_driver::type_id::create("drv", this);
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    if (get_is_active() == UVM_ACTIVE) drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction

endclass
