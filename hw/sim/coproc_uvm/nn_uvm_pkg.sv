// Description: UVM environment of the NN co-processor (nn_coproc_top with one
//              RM), driven through its APU port. One class per file in uvm/,
//              in dependency order.

package nn_uvm_pkg;

  import uvm_pkg::*;
  `include "uvm_macros.svh"

  import nn_coproc_pkg::*;
  import nn_weights_pkg::*;

  localparam int unsigned N_FEAT = 21;

  `include "uvm/nn_apu_item.svh"
  `include "uvm/nn_apu_driver.svh"
  `include "uvm/nn_apu_monitor.svh"
  `include "uvm/nn_apu_agent.svh"
  `include "uvm/nn_golden.svh"
  `include "uvm/nn_scoreboard.svh"
  `include "uvm/nn_coverage.svh"
  `include "uvm/nn_env.svh"
  `include "uvm/nn_seq_lib.svh"
  `include "uvm/nn_test_lib.svh"

endpackage
