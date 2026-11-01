// Description: APU port of the NN co-processor (nn_coproc_top apu_*) as seen by
//              the UVM bench: the pins, one clocking block for the driver and one
//              for the monitor, and the protocol rules as assertions.
//
//              Protocol: a request is accepted on a rising edge with req & gnt;
//              exactly one answer (rvalid, result) follows, at least one cycle
//              later; the core issues no request while one is outstanding.

interface nn_apu_if (
    input logic clk
);

  logic        rst_n;
  logic        req;
  logic        gnt;
  logic [ 5:0] op;
  logic [31:0] a;
  logic [31:0] b;
  logic        rvalid;
  logic [31:0] result;
  logic        decouple;

  // Inputs sampled just before the edge, outputs driven just after it
  clocking drv_cb @(posedge clk);
    default input #1step output #1;
    output req, op, a, b;
    input gnt, rvalid, result;
  endclocking

  clocking mon_cb @(posedge clk);
    default input #1step;
    input req, gnt, op, a, b, rvalid, result;
  endclocking

  // Protocol checks (they hold for any sequence, so they live with the pins)
  a_req_known :
  assert property (@(posedge clk) disable iff (!rst_n) req |-> !$isunknown({op, a, b}))
  else $error("nn_apu_if: request with X/Z on op, a or b");

  a_result_known :
  assert property (@(posedge clk) disable iff (!rst_n) rvalid |-> !$isunknown(result))
  else $error("nn_apu_if: answer with X/Z on result");

  a_one_outstanding :
  assert property (@(posedge clk) disable iff (!rst_n) req && gnt |=> !req throughout rvalid [-> 1])
  else $error("nn_apu_if: request while another one is outstanding");

endinterface
