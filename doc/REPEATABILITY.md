# Repeatability campaigns (N = 30)

Every board test of the two thesis systems was repeated 30 times on 2026-10-05, so that
each reported number is backed by a sample rather than a single run:
- **the DRAM system** (Stage 1, `~/simplyv_ddr`): CV32E40P + MIG DDR3 + 32 KiB System
  Cache on the Arty A7-35T, current build (`build/`, timing met);
- **the co-processor system** (Stage 2 with step 11): the NN co-processor in the DFX
  partition, the RMs computing features and inference. It ran on the Arty A7-35T
  (`hw/xilinx/build_arty_feat`, the smaller feature unit) and on the Nexys A7-100T
  (`build_nexys_feat` in the Nexys worktree, the first feature unit).

All programs run at 20 MHz and report `mcycle` counts over the UART.

## Method

| | |
|---|---|
| drivers | `sw/host/campaign_dram.sh` (Stage 1, since moved to `~/simplyv_ddr_nexys/sw/host/`), `sw/host/campaign_coproc.sh` (co-processor, since removed), both on top of `sw/host/board_jtag.sh` |
| statistics | `sw/host/campaign_stats.py`: per test the pass rate; per metric n, mean, sample std, min, max, median, 95 % CI of the mean (Student t, 29 degrees of freedom) |
| raw data | `doc/figures/data/campaign/<campaign>/<test>/run_NN.log` (UART with host time, `.gdb`, Vivado logs); per campaign `runs.csv` (one row per run and metric) and `stats.md` (every metric) |
| campaigns | `arty_ddr`, `arty_coproc`, `nexys_coproc` |
| a run | the program is loaded by GDB over OpenOCD and runs to `_exit_wfi_*`; the UART log ends at its `RESULT:` line |
| bitstream loads | DRAM: before every JTAG test and before CPU runs 1, 11, 21. Co-processor: once per campaign, RMs B and C as partials. |

## DRAM system (Arty A7-35T)

| Test | Runs | Result | Mean ± std over the runs |
|---|---|---|---|
| bitstream load + MIG calibration + JTAG DDR3 test (92 words) | 30 | **30 / 30 PASS** | — |
| `ddr_memtest`, 4 MiB, two patterns | 30 | **30 / 30 PASS, 0 errors** | write 100,663,398 ± 0; read + check 248,303,871 ± 42 / 248,303,855 ± 34 cycles |
| `mem_lat` (9 access kinds) | 30 | 30 / 30 | cache hit 18.0, miss 24.0 / 25.5, BRAM 12.9 cycles, all ± 0; store miss 15.57 ± 0.05 |
| `ae_opt`, all BRAM | 30 | 30 / 30 bit-exact | 167,232 ± 0 cycles/window |
| `ae_opt_ddr`, network + windows in cached DDR3 | 30 | 30 / 30 bit-exact | 176,483 ± 0 cycles/window |
| `ae_ride`, whole dataset, hop 104 | 30 | **30 / 30, 2,166 / 2,166 scores each** | 176,769 ± 0 cycles/window; fastest window 175,390 ± 1, slowest 178,324 ± 1 |

- 36 bitstream loads, each with a MIG calibration, all succeeded.
- Recorded in `~/simplyv_ddr/doc/STAGE1_RESULTS.md` §11.

## Co-processor system

Each program ran 30 times on each board. Every value below was **identical in all 30
runs** (std 0), so the table gives one number per cell.

| Program (RM) | Metric | Arty A7-35T | Nexys A7-100T |
|---|---|---|---|
| `ae_opt` | CPU window | 167,232 | 167,232 |
| `ae_coproc` (A) | inference on the co-processor / window with CPU features | 550 / 104,409 | 550 / 104,409 |
| `ae_coproc_axi` (A) | inference over NNCTL | 958 | 958 |
| `coproc_bench` (A) | APU inference (11 WRF2 + RUN + WAIT) / RM busy | 920.87 / 391 | 920.87 / 391 |
| `ae_feat` (A, B / C) | features; whole window | **657; 1,089 / 1,125** | 654; 1,086 / 1,122 |
| `ae_feat_axi` (A, B / C) | features; whole window | 721; 1,144 / 1,180 | 718; 1,141 / 1,177 |
| pass rate | all 11 programs × RMs | **330 / 330** | **330 / 330** |

- The Arty's feature unit is the smaller one (`STAGE2_RESULTS.md` Q9), with FFIN 3 cycles
  longer. That is the whole difference between the boards.

**Swap test** (test c5). 32 partial reconfigurations, C → B → greybox → A in 8 rounds,
5 s apart, 30 MHz TCK, while `coproc_loop_feat` checks every window from its raw samples:

| | Arty A7-35T | Nexys A7-100T |
|---|---|---|
| windows checked / bad | 1,759,439 / **0** | 1,737,599 / **0** |
| partial size | 709,187 B | 1,071,171 B |
| partial load, ms (mean ± std, min-max) | 259 ± 10 (241-280), CI ± 3.5 | 372 ± 10 (357-396), CI ± 3.4 |
| RP decoupled per swap, ms | 639 ± 28 (576-698), CI ± 9.8 | 738 ± 34 (653-796), CI ± 11.7 |
| `err` answers (other error codes) | 9, all in seconds that contained a swap | 15, all in seconds that contained a swap |

## Findings

- **No failure in any repeated test:** 180 DRAM-system runs and 660 co-processor runs
  passed, every window bit-exact. Across 64 partial reconfigurations, 3.5 million windows
  were checked with `bad = 0`.
- **The cycle counts are deterministic.** Code, data and the co-processor are on-chip
  (BRAM, NNMEM), and the 20 MHz SoC has no shared resource that varies, so every run gives
  the same count. The single-run numbers in `STAGE2_RESULTS.md` and `STAGE1_RESULTS.md`
  are exact, not samples.
- **DDR3 adds a few cycles of noise, no more:** refresh collisions move a 248-million-cycle
  memtest pass by ±42 cycles and the slowest/fastest ride window by ±1. Per-window averages
  do not move.
- **Only host-driven reconfiguration varies.** JTAG load and decouple times spread by
  about ±10 ms and ±30 ms. They scale with the partial's size, which is set by the Pblock.

## Interruptions

- The host stopped the DRAM campaign once (low memory during a parallel Vivado build, not
  a board fault) after JTAG test run 27. Runs 28-30 and the CPU tests followed later on
  the same bitstream.
- The first Arty swap test never started its monitor (OpenOCD not up after the preceding
  swap) and lost the JTAG device after 6 swaps. The log is in
  `doc/figures/data/campaign/arty_swap_attempt1/`. `campaign_coproc.sh` now checks that
  the monitor started and retries once; the rerun is the result above.

## Reproduce

```bash
source /tools/Xilinx/Vivado/2024.2/settings64.sh; export PATH=/opt/riscv32/bin:$PATH

# DRAM system (Arty): Stage 1's settings
(cd ~/simplyv_ddr && source settings.sh embedded arty_a7_35t &&
 N=30 ~/riscv_co-processor/sw/host/campaign_dram.sh ~/riscv_co-processor/doc/figures/data/campaign/arty_ddr)

# co-processor system, Arty
source settings.sh embedded arty_a7_35t
N=30 sw/host/campaign_coproc.sh hw/xilinx/build_arty_feat doc/figures/data/campaign/arty_coproc

# co-processor system, Nexys (its worktree's settings and programs; UART through screen)
(cd ~/riscv_co-processor_nexys && source settings.sh embedded nexys_a7_100t && cd ~/riscv_co-processor &&
 UART_SCREEN=nexys EXAMPLES=~/riscv_co-processor_nexys/sw/SoC/examples N=30 \
 sw/host/campaign_coproc.sh ~/riscv_co-processor_nexys/hw/xilinx/build_nexys_feat doc/figures/data/campaign/nexys_coproc)

python3 sw/host/campaign_stats.py doc/figures/data/campaign/arty_coproc --md stats.md --csv runs.csv
```

One campaign at a time: both boards share OpenOCD and `hw_server` handling in `board_jtag.sh`.
