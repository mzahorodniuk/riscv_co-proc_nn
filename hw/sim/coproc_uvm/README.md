# UVM bench of the NN co-processor

The DUT and golden vectors are the same as in [../coproc_rm](../coproc_rm): `nn_coproc_top`, with one
network RM behind the shim, driven through its APU port. This bench does not use a directed
testbench that checks its own results. It uses UVM: sequences generate traffic, a monitor
observes it, and a scoreboard with a reference model checks each answer. It runs on the
Vivado simulator (xsim), which ships UVM 1.2 precompiled (`-L uvm`).
Verilator, which the other benches use, does not yet support full UVM.

## Running

```
make                             # nn_smoke_test on RM Q
make TEST=nn_vector_test N=1000  # the first 1000 golden vectors (N=0: all 6262)
make TEST=nn_rand_test SEED=7    # constrained-random traffic with seed 7
make regress                     # smoke, vector, rand x SEEDS (default 1-5)
make cov                         # merge the coverage of every run so far -> HTML
make waves TEST=nn_rand_test     # run with every signal logged; open the .wdb in xsim --gui
make NN_RM=f ...                 # RM F (FINN) instead of RM Q (hls4ml)
make VERBOSITY=UVM_HIGH ...      # print every transaction (monitor and scoreboard)
```

Vivado is found through `$XILINX_VIVADO` (set by `settings64.sh`), else `/tools/Xilinx/Vivado/2024.2`.

## The flow: compile once, run many

| step | tool | output (in `build/<rm>/`) | redone when |
|---|---|---|---|
| 1. compile | `xvlog` (`-sv -L uvm` for SV) | `xsim.dir/work` | a source changes (about 10 s) |
| 2. elaborate | `xelab -L uvm` | snapshot `tb_top` | after a compile (about 3 min: the HLS RTL and UVM are translated to C) |
| 3. simulate | `xsim tb_top -R` | `<test>_<seed>.log`, `xsim.covdb/<test>_<seed>` | every run (10-30 s) |
| 4. coverage | `xcrg` | `cov_report/` | `make cov` |

Neither the test nor the seed is compiled into the snapshot. Both are passed at run time
(`+UVM_TESTNAME`, `-sv_seed`), so a regression is a set of step-3 runs on the same snapshot.
A run passes when the log contains `TEST PASSED`, which means no `UVM_ERROR` or `UVM_FATAL`
was reported.

## Structure

```
tb_top.sv               clock, reset, DUT, NNMEM model; puts the interface in the
                        config db and calls run_test()
nn_apu_if.sv            APU pins, clocking blocks, protocol assertions (SVA)
nn_uvm_pkg.sv           the package: includes uvm/*.svh in dependency order
uvm/
  nn_apu_item.svh       transaction: op, a, b, idle -> result, latency; random constraints
  nn_apu_driver.svh     item -> pins (req/gnt handshake, waits for rvalid)
  nn_apu_monitor.svh    pins -> items on an analysis port (reads the pins only)
  nn_apu_agent.svh      sequencer + driver + monitor
  nn_golden.svh         vectors_<rm>.txt: features -> recon, score
  nn_scoreboard.svh     reference model of the RM state; predicts and compares each answer
  nn_coverage.svh       covergroup: op, answer kind, latency, op x answer
  nn_env.svh            agent; monitor -> scoreboard and coverage
  nn_seq_lib.svh        sequences: info, infer (one golden vector), rand
  nn_test_lib.svh       tests: smoke, vector, rand
```

```
           test  ── picks sequences, loads nn_golden into the config db
             │
            env
   ┌─────────┼──────────────┐
 agent    scoreboard     coverage
 ┌─┴───────┐   ▲              ▲
sqr → drv  mon ┴──────────────┘  (analysis port)
       │    ▲
       ▼    │
     nn_apu_if  ──  nn_coproc_top (+ RM)  ──  NNMEM model
```

The pieces are independent of each other:

- **Sequences only make stimulus.** `nn_infer_seq` writes a golden vector's features and
  runs the network. It does not know the expected score.
- **The monitor sees only pins.** If the driver were replaced by a real core (the SoC
  bench), the monitor, scoreboard and coverage would still work as a passive agent.
- **The scoreboard predicts from what it observes.** It tracks the feature registers from
  WRF2. On RUN it looks up the outputs by those features in the golden set. Then it checks
  WAIT and RDO. Because the model has no timing, answers that depend on whether the RM is
  still busy are accepted either way. The model then updates its state from the answer it
  actually observed.
- **Coverage measures what was exercised.** The smoke test alone reaches about 84%. The
  regression with five random seeds reaches 100% of the op x answer cross. Random traffic,
  not a directed step, reaches cases such as RUN, WRF2 or FCLR while busy.

## Adding things

- A new test: a class in `nn_test_lib.svh` that extends `nn_base_test` and overrides
  `stimulus()`. Run it with `make TEST=<name>`. No rebuild is needed beyond the compile
  step it triggers.
- A new scenario: a sequence in `nn_seq_lib.svh`. Sequences nest (`nn_rand_seq` starts
  `nn_infer_seq`).
- New checks: in the scoreboard, for answers, or as assertions in `nn_apu_if.sv`, for the
  protocol.
- Not covered yet: FWIN/FFIN on raw windows, RUN from and to NNMEM, decouple and timeout.
  Each needs a sequence and a model extension. The directed bench in `../coproc_rm`
  covers the first two.
