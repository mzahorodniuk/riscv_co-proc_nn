// Description: Tests, chosen at run time with +UVM_TESTNAME=<test>.
//
//              nn_smoke_test   INFO and error answers, then 10 inferences
//              nn_vector_test  inferences on the first +N=<n> golden vectors
//                              (default 200; 0 = all)
//              nn_rand_test    constrained-random traffic, +N=<n> items (default
//                              2000); the seed is xsim's -sv_seed

class nn_base_test extends uvm_test;
  `uvm_component_utils(nn_base_test)

  nn_env    env;
  nn_golden golden;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    string vfile;
    super.build_phase(phase);
    if (!$value$plusargs("VECTORS=%s", vfile)) `uvm_fatal("CFG", "no +VECTORS=<file>")
    golden = nn_golden::type_id::create("golden");
    golden.load(vfile);
    uvm_config_db#(nn_golden)::set(this, "*", "golden", golden);
    env = nn_env::type_id::create("env", this);
  endfunction

  function void end_of_elaboration_phase(uvm_phase phase);
    uvm_top.print_topology();
  endfunction

  // The sequences of the test (the default runs none)
  virtual task stimulus();
  endtask

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    stimulus();
    phase.drop_objection(this);
  endtask

  function void report_phase(uvm_phase phase);
    uvm_report_server rs = uvm_report_server::get_server();
    if (rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL) == 0)
      `uvm_info("TEST", "TEST PASSED", UVM_NONE)
    else `uvm_info("TEST", "TEST FAILED", UVM_NONE)
  endfunction

  protected function int unsigned plusarg_n(int unsigned dflt);
    int unsigned n;
    return $value$plusargs("N=%d", n) ? n : dflt;
  endfunction

endclass

class nn_smoke_test extends nn_base_test;
  `uvm_component_utils(nn_smoke_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  task stimulus();
    nn_info_seq  info  = nn_info_seq::type_id::create("info");
    nn_infer_seq infer = nn_infer_seq::type_id::create("infer");
    info.start(env.agent.sqr);
    for (int i = 0; i < 10; i++) begin
      infer.vec_idx = i;
      infer.start(env.agent.sqr);
    end
  endtask

endclass

class nn_vector_test extends nn_base_test;
  `uvm_component_utils(nn_vector_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  task stimulus();
    nn_infer_seq infer = nn_infer_seq::type_id::create("infer");
    int unsigned n = plusarg_n(200);
    if (n == 0 || n > golden.vecs.size()) n = golden.vecs.size();
    for (int i = 0; i < n; i++) begin
      infer.vec_idx = i;
      infer.start(env.agent.sqr);
    end
  endtask

endclass

class nn_rand_test extends nn_base_test;
  `uvm_component_utils(nn_rand_test)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  task stimulus();
    nn_rand_seq rs = nn_rand_seq::type_id::create("rs");
    if (!rs.randomize() with {n_items == local::plusarg_n(2000);})
      `uvm_fatal("RAND", "nn_rand_seq")
    rs.start(env.agent.sqr);
  endtask

endclass
