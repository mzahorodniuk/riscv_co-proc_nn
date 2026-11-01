// Description: Turns nn_apu_items into pin activity, like the core's APU
//              dispatcher: wait idle cycles, hold req until it is granted, then
//              wait for the answer and hand the result back to the sequence.

class nn_apu_driver extends uvm_driver #(nn_apu_item);
  `uvm_component_utils(nn_apu_driver)

  virtual nn_apu_if vif;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual nn_apu_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "no virtual nn_apu_if in the config db")
  endfunction

  task run_phase(uvm_phase phase);
    vif.drv_cb.req <= 1'b0;
    vif.drv_cb.op  <= '0;
    vif.drv_cb.a   <= '0;
    vif.drv_cb.b   <= '0;
    wait (vif.rst_n === 1'b1);
    forever begin
      seq_item_port.get_next_item(req);
      drive(req);
      seq_item_port.item_done();
    end
  endtask

  protected task drive(nn_apu_item it);
    int unsigned t;
    repeat (it.idle) @(vif.drv_cb);
    vif.drv_cb.req <= 1'b1;
    vif.drv_cb.op  <= it.op;
    vif.drv_cb.a   <= it.a;
    vif.drv_cb.b   <= it.b;
    // Accepted on the first edge that sees gnt (low only while the shim resets the RP)
    do @(vif.drv_cb); while (!vif.drv_cb.gnt);
    vif.drv_cb.req <= 1'b0;
    t = 0;
    do begin
      @(vif.drv_cb);
      t++;
    end while (!vif.drv_cb.rvalid);
    it.result  = vif.drv_cb.result;
    it.latency = t;
  endtask

endclass
