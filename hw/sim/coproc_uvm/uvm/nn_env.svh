// Description: The environment: one APU agent, with its monitor feeding the
//              scoreboard and the coverage collector.

class nn_env extends uvm_env;
  `uvm_component_utils(nn_env)

  nn_apu_agent  agent;
  nn_scoreboard sb;
  nn_coverage   cov;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    agent = nn_apu_agent::type_id::create("agent", this);
    sb    = nn_scoreboard::type_id::create("sb", this);
    cov   = nn_coverage::type_id::create("cov", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    agent.mon.ap.connect(sb.item_imp);
    agent.mon.ap.connect(cov.analysis_export);
  endfunction

endclass
