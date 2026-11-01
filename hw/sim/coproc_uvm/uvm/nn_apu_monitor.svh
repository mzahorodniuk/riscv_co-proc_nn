// Description: Watches the APU pins only (it never talks to the driver) and
//              publishes every completed transaction on its analysis port, for
//              the scoreboard and the coverage collector.

class nn_apu_monitor extends uvm_monitor;
  `uvm_component_utils(nn_apu_monitor)

  virtual nn_apu_if vif;
  uvm_analysis_port #(nn_apu_item) ap;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    ap = new("ap", this);
    if (!uvm_config_db#(virtual nn_apu_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "no virtual nn_apu_if in the config db")
  endfunction

  task run_phase(uvm_phase phase);
    nn_apu_item  cur;
    int unsigned t;
    forever begin
      @(vif.mon_cb);
      if (vif.rst_n !== 1'b1) begin
        cur = null;
        continue;
      end
      if (cur != null) t++;
      if (vif.mon_cb.rvalid) begin
        if (cur == null) `uvm_error("MON", "answer without an outstanding request")
        else begin
          cur.result  = vif.mon_cb.result;
          cur.latency = t;
          `uvm_info("MON", cur.convert2string(), UVM_HIGH)
          ap.write(cur);
          cur = null;
        end
      end
      if (vif.mon_cb.req && vif.mon_cb.gnt) begin
        cur    = nn_apu_item::type_id::create("cur");
        cur.op = vif.mon_cb.op;
        cur.a  = vif.mon_cb.a;
        cur.b  = vif.mon_cb.b;
        t      = 0;
      end
    end
  endtask

endclass
