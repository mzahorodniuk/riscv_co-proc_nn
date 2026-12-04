# Stage 2: DFX NN co-processor on the CV32E40P (Nexys A7-100T; Arty A7-35T until step 14)

Goal: take the autoencoder's inference off the CPU. It moves onto an ISA-coupled
co-processor on the core's APU port. The co-processor holds the network in LUTs and sits
in a Dynamic Function eXchange (DFX) partition, so a model swap is a partial
reconfiguration loaded over JTAG. The thesis is the infrastructure; the autoencoder (AE)
is the workload that exercises and measures it.

This file is the working plan for this repository. Update the status column and the
"Log" section as steps complete.

Stage 1 is the baseline: DDR3 + System Cache, measured and documented in the Stage 1
repository `riscv_ddr` (local `~/simplyv_ddr`, remote `stage1` here), commit `34a045b`,
`doc/STAGE1_RESULTS.md`. Every Stage 1 number below comes from there.

---

## 1. Target architecture

```
 STATIC (40 MHz, one clock)                                    RECONFIGURABLE PARTITION (Pblock)
 UART ◄─PBUS─┐                                                  ┌───────────────────────────────┐
 JTAG ─ dbg ─┼─► MBUS ─┬─► BRAM_0 64 KiB (code, stack)          │ nn_rp  (RM_A | RM_B | grey)   │
 CV32E40P ───┘         └─► NNMEM (dual-port BRAM) port A        │  8 × DSP48E1 MAC lanes        │
   │ APU (req/gnt/ops/op/rvalid/result)        port B ──────────┤  weights/bias/mult in LUT ROM │
   └──► nn_coproc_top: shim + decoupler + RP reset ◄── cmd/rsp ─┤  requant unit, feature regs   │
            ▲ VIO probe_out: decouple (driven from the host)    └───────────────────────────────┘
```

Decisions already taken (owner, 2026-09-24; do not reopen):

- **Inference first.** Feature extraction comes later, in the same Pblock and on the same
  RP ports, which are sized for it now.
- **No DDR3.** The Stage 2 SoC is BRAM-only. This repository starts from plain upstream,
  so it never had DDR3 (§5).
- **Input.** The 8 golden windows only, in the dual-port BRAM (NNMEM). No whole-dataset
  run in Stage 2.
- **Reconfiguration** is done from the host over JTAG (Vivado hw_manager). No ICAP in
  this milestone.
- **Reconfigurable Modules (RMs).**
  - RM_A: the current int12 network (`weights_i12.h`).
  - RM_B: a second network of the same shape, re-exported to int12.
  - A greybox.
  - The MAC count is a parameter (default 8), so width RMs can be added later.
- **Coupling through the APU**, not the EX stage. The APU's `req`/`gnt`/`rvalid`
  handshake is what makes a clean RP boundary possible.
- **The RP is plain RTL**, not a packaged IP. It uses no clocks, BUFGs or clock gating
  (only clock enables). Both sides of the boundary are registered.
- **Static shim.** It always answers the core (`gnt` tied to 1; error on timeout, while
  decoupled, or with no RM present), so a missing, hung or reconfiguring RM can never
  deadlock the CPU or lock out GDB.
- **The core's simulation clock gate** is replaced with an FPGA pass-through by the owner
  (step 0).

### RP port list (fixed now)

- `clk`, `rst_n`
- `cmd_valid`, `op[6]`, `a[32]`, `b[32]`
- `rsp_valid`, `rsp_data[32]`
- memory port B: `en`, `we[4]`, `addr[13]`, `wdata[32]`, `rdata[32]`
- `spare_in[32]`, `spare_out[32]`, `irq`

### Instruction set

- custom-0 `0x0b`, R-type, funct3 = 000, op = funct7[5:0]; funct7[6] = 1 is illegal.
- **rd = x0 is illegal.** An in-flight APU op writing x0 would stall almost every later
  instruction.
- The encoding is static across RMs; an RM answers an error for ops it does not
  implement.
- From C: `.insn r 0x0b, 0, OP, rd, rs1, rs2`.

| op | name | meaning |
|---|---|---|
| 0x00 | INFO rs1=sel | 0: shim magic/version/decoupled/RM-present. 1: RM_ID. 2: weight CRC. 3: capabilities |
| 0x01 | WRF2 rs1=k, rs2={f[2k+1],f[2k]} | load two Q2.14 features (11 per window) |
| 0x02 | RUN rs1=src, rs2=dst | start inference. src 0 = feature registers, else an NNMEM address. dst = recon output address (0 = none) |
| 0x03 | STAT | busy/done/error, cycles of the last run |
| 0x04 | WAIT | block until done (bounded by the shim timeout); returns the score, or <0 on error |
| 0x05 | RDO rs1=idx | recon[0-20], latent 32-33, score 63, features 64-84 |
| 0x10 | FCLR | clear the feature accumulators (step 11) |
| 0x11 | FWIN rs1=addr, rs2=n | accumulate n samples `int16[n][3]` from NNMEM; answers when read, with the sample count |
| 0x12 | FFIN rs1=chain, rs2=dst | 21 features into the feature registers; chain = 1 then runs the network (dst as RUN) |
| 0x13-0x1F | reserved | feature extraction |
| 0x20-0x3F | RM-specific | |

The input scale `AE_IN_SCALE_RECIP_Q30` is per model, so it lives inside the RM.

---

## 2. Facts established (verified, not assumed)

### Board and toolchain

Same as Stage 1: Arty A7-35T (`xc7a35ticsg324-1L`), 20,800 LUT, 50 BRAM36, 90 DSP,
Vivado 2024.2 at `/tools/Xilinx/Vivado/2024.2`, RISC-V GCC in `/opt/riscv32/bin`, UART on
`/dev/ttyUSB1` at 9600 baud, Verilator 5.052 at `~/.local/bin`.

A Nexys A7-100T is also plugged in. `settings.sh` pins each board's USB serial
(`XILINX_JTAG_SERIAL`: Arty `210319754174`, Nexys A7-100T `210292B065FF`), so
Vivado and OpenOCD reach the board named by `source settings.sh` whatever the
plug order. Use `$XILINX_UART_DEV` instead of `/dev/ttyUSBn`.

**Board policy (owner, 2026-10-15).** The Nexys A7-100T is the only co-processor board
from now on (`source settings.sh embedded nexys_a7_100t`). Its line is branch `nexys` in
the worktree `~/riscv_co-processor_nexys` (step 15 plus `main` merged; remote `nexys`).
`main` in `~/riscv_co-processor` is the Arty line and stays as it is.

### DFX on this part

- **DFX is available.** Vivado 2024.2 accepts `PR_FLOW 1` for `xc7a35ticsg324-1L` in an
  on-disk project, with no licence error. (An in-memory project refuses it: "not
  supported for Diskless project".)
- **2 ICAPE2 sites.**
- **Clock regions.** Each has 20 DSP sites:

  | Region | Slices |
  |---|---|
  | X0Y0 | 1,200 |
  | X0Y1 | 1,200 |
  | X0Y2 | 1,800 |
  | X1Y0 | 1,500 |
  | X1Y1 | 1,500 |
  | X1Y2 | 950 |

  Vivado reports 120 usable DSP sites (the 50T die), against 90 in the 35T datasheet.
  Check the Pblock's DSP sites against that limit.
- **Utilization.** The Stage 1 design had every region 90-97% full except X1Y2 (833/950).
  Without DDR3 the static SoC drops to about 12.3k LUT functions: Stage 1 "step 0" build,
  12,298 LUTs, BRAM 18.5, WNS +12.305 ns, WHS -0.168 ns.

### Core (cv32e40p v1.8.3)

- **No CV-X-IF.** The APU is the only coprocessor hook, and with FPU=0 it is compiled out:
  - `cv32e40p_core.sv:127` sets `APU = (FPU==1)`;
  - `cv32e40p_ex_stage.sv:330` gates `gen_apu` on `FPU==1`;
  - `cv32e40p_top.sv` `no_fpu_gen` ties `apu_gnt`/`rvalid`/`rdata` to 0.
- **custom-0 is free.** With `COREV_PULP=0`, custom-0 (`0x0b`) decodes as illegal.
- **The FPU=0 build drops the jalr stall.** It removes the rd dependency check for `jalr`
  (`cv32e40p_controller.sv:1372`, `FPU && apu_read_dep_for_jalr_i`). The patch must
  re-enable it for the co-processor.
- **Long APU ops (lat = 3).**
  - Readers and writers of rd stall.
  - Only one lat = 3 op can be outstanding.
  - Interrupts are taken mid-op.
  - Every CSR instruction stalls while the APU is busy (`id_stage.sv:920`
    `csr_apu_stall`); that includes those in handlers and debug.
  - Holding `gnt` low would stall EX.
  - `rvalid` is a single pulse, exactly once per accepted request.
- **BRAM_0** is `blk_mem_gen` in AXI4 mode with no user port B. NNMEM needs its own block.

### Workload

- **Network.** 21→32→2→32→21, 1,472 MACs (`sw/SoC/examples/ae_common/ae_kernel.h:155-198`).
- **Types.**
  - Weights: int12 codes stored as int16, symmetric per output row.
  - Biases: int32, below 2^24.
  - Multipliers: Q30 int32, below 2^24.
  - Accumulator: int32 (29 bits suffice).
- **Requantization.** ReLU on the accumulator (L0 and L2), then
  `round_half_away(acc*m >> 30)`, then clamp ±2047 (L0-L2). L3 is a truncating int16
  cast.
- **Input requantization.** Features by `AE_IN_SCALE_RECIP_Q30`, same rounding, clamp
  ±2047.
- **Score.** `Σ|recon - feat|`.
- **Exporter.** `~/maintenance_prediction/scripts/common.py`: `build()`,
  `int_forward()`. The same-shape models are in `models/quantized/daeparam_*.pt`.
- **Stage 1 references (cycles/window).**

  | Configuration | Feature | Inference | Total |
  |---|---|---|---|
  | all-BRAM `ae_opt` | 103,419 | 63,813 | 167,232 |
  | Stage 1 system (DDR3 + cache) | 106,203 | 70,566 | 176,769 |

  Inference alone caps the end-to-end gain at about 1.6x.

---

## 3. Work plan

Each step ends with a gate that must pass before the next starts. Make one local commit
per completed step, or per coherent sub-step.

| # | Step | Gate | Status |
|---|---|---|---|
| R | Repository setup | `hello_world` on the board | done |
| 0 | Clock gate → pass-through (**owner**) | no TIMING-14; clk_20 WHS ≥ 0; `hello_world`, `ae_opt` 167,232 | done |
| 1 | Baseline on the clean tree | about 12.3k LUT functions; `ae_opt` 167,232 bit-exact | skipped (owner): covered by step R |
| 2 | Core APU patch + echo co-processor (static) | Verilator integration sim; board echo test; `ae_opt` still 167,232 | done |
| 3 | RM exporter + `nn_rp` RTL + unit testbench | RM_A and RM_B bit-exact in sim | done |
| 4 | **Static co-processor on the board (no DFX)** | 8 golden windows bit-exact; inference cycles vs 63,813; utilization | done (timing closed in 9b) |
| 5 | NNMEM dual-port BRAM + port B | RUN from NNMEM bit-exact | done (timing closed in 9b) |
| 6 | Shim hardening: VIO decouple, timeout, RP reset | decouple mid-loop gives errors, not a hang; GDB still halts | done |
| 7 | Pblock in the non-DFX build | RM ≤ 60% of the Pblock; timing met | merged into 8 (the DFX build checks the fit) |
| 8 | Project-mode DFX build | `pr_verify`; full + partial A/B/grey | done |
| 9 | Swap on the board: A → B → grey → A | bit-exact after every swap, no CPU reset; size and load time | done (timing closed in 9b) |
| 9b | Re-run 4/5/9 on the step-0 core (DFX build) | WHS ≥ 0 in impl_1/b/grey; `pr_verify`; `ae_coproc` PASS; swap bad = 0 | done |
| 12 | AXI front-end (NNCTL) + arbiter, for cores without the APU | APU and AXI paths bit-exact on CV32E40P; `ae_coproc_axi` PASS on Ibex (same RP, no core patch) | done |
| 13 | RM C: an AE of another shape in the same RP | RM C bit-exact in sim; swap A → C → B → grey → A on the board, bad = 0 | done |
| 14 | Port to the Nexys A7-100T (no DDR3 needed) | DFX build with timing met; swap test on the Nexys; area vs Arty | done |
| 10 | Evaluation: questions, tests, `doc/STAGE2_RESULTS.md` with plots and diagrams | every question answered by a measurement; reproducible | done |
| 11 | Feature extraction in the RM (FCLR/FWIN/FFIN), Nexys first | features and scores bit-exact in sim (dataset + edge windows); `ae_feat` PASS on the Nexys for A/B/C, APU and AXI; swap test with features, bad = 0 | done on the Nexys and on the Arty (smaller feature unit, Pblock 1,300 slices) |
| 15 | RM H: the network from hls4ml + Vitis HLS instead of hand-written RTL (Nexys) | healthy/faulty separation holds; RM H exact against the HLS C model in sim; DFX build (wide Pblock) with timing met and `pr_verify`; `ae_feat` PASS with H; swap test A → H → C → grey → A, bad = 0. Stage 2: HLS features bit-exact in csim (2,323 windows), WIN at II = 1; `coproc_rm FEAT=hls` PASS for a b c h q f; `coproc_soc` PASS; DFX build `FEAT=hls` with timing met and `pr_verify`; `ae_feat[_axi]` PASS per RM; swap test bad = 0 | done on the Nexys: stage 1 (2026-10-11), stage 2, the features in HLS (2026-10-20, `build_nexys_feathls`) |
| 16 | Ethernet management: W5500 on Pmod JA, UART, example start and DFX over the network (Nexys) | `ping`; UART over TCP; `hello_world` and `ae_feat` started over Ethernet only; swap A → H → C → grey → A through ICAP with `coproc_loop_feat`, bad = 0; timing met, `pr_verify` | done |
| 17 | Sensor DMA: SPI sensor on Pmod JB → NNMEM ring → co-processor on a DMA interrupt (Nexys) | 17a: NNMEM image byte-exact in sim (hop 1/2/104, wrap, mirror), counters, AXI error stops the DMA; 17b: timing met, `pr_verify`, `ae_feat` PASS; 17c: FHI rides through the emulator at hop 104 and 1, scores bit-exact, MISSED = 0; 17d: the same from an STM32 | 17a-17c done; 17d (STM32) waits for the owner's wiring |
| 18 | Brevitas QAT → QONNX → RM F (FINN) and RM Q (hls4ml), tested on CV32E40P, Ibex, PicoRV32, MicroBlaze-V (Nexys) | 18a: power-of-two/FLOOR QONNX, integer reference == QONNX float64, separation holds; 18b/18d: Q and F exact against the QONNX golden in `coproc_rm`, F == Q; 18f: `coproc_soc` PASS on 3 cores × a/h/f/q; 18g/18h: DFX builds with timing met and `pr_verify`, board matrix PASS, swap bad = 0 | done (results in `STAGE2_RESULTS.md` Q12) |
| 19 | The core reads the sensor: AXI Quad SPI on PBUS, DRDY on PLIC 7; sensor DMA behind `SDMA=1` (Nexys) | 19a: `make config` clean, `hw/sim/sens_emu` PASS (latched DRDY, OVR, registers), `hw/sim/sdma` still PASS; 19b: software builds, `ae_stream` unchanged; 19c: `SDMA=0` DFX build with timing met and `pr_verify`, `ae_feat` PASS, WHO_AM_I 0x6C over the Quad SPI, all 20 rides at hop 104 and hop 1 (played at 416 Hz) bit-exact with OVR = 0; `SDMA=1` still builds and `ae_stream` PASS | done (2026-10-20, `build_nexys_senscpu`; results in `STAGE2_RESULTS.md` Q13) |
| 20 | Clean-up: only the QONNX RMs (hls4ml Q, FINN F), the greybox and the core's sensor path stay | every remaining simulation PASS (`coproc_rm` q f, `coproc_soc all-cores`, feature csim); Vivado lint of the default design clean; every example builds (CV32E40P, PicoRV32) | done (2026-10-20; no new bitstream yet) |

Steps 12-14 were added by the owner on 2026-09-30, after step 9; they run before
step 10, which evaluates the finished system. RM B's model choice (step 3, "owner to
confirm") is left to the evaluation stage after Stage 2.

### Step R — Repository setup

- **Base.** Upstream HiSA-Team Simply-V `board/arty-a7` at `f2cca54`: the current upstream
  head and the base of the Stage 1 work.
- **Cherry-picks from `stage1`.**

  | Commit | What |
  |---|---|
  | `c637ed5` | build fixes |
  | `fbc2659` | A7-35T retarget |
  | `f1b8022` | CDMA removal, minus its `DDR3_PLAN.md` hunk |

  The tree then matches Stage 1's `f1b8022` exactly, apart from the doc.
- **AE software** copied from `34a045b`: `ae_common` (without `ae_ddr.ld`) and `ae_opt`.
  The DDR examples are not taken.
- **Ignored state to restore.**
  - `git submodule update --init sw/SoC/lib/tinyio`
  - `make -C hw/units` (fetches the cores; needs the network)
  - a full `make xilinx`
- **Gate:** `hello_world` stops at `_exit_wfi_ok` and prints "Hello World!".

### Step 0 — Clock gate (owner) — done 2026-09-25

The file was `hw/units/custom_cv32e40p/rtl/cv32e40p_sim_clock_gate.sv`, module
`cv32e40p_clock_gate`. `cv32e40p_sleep_unit.sv:154` (`core_clock_gate_i`) instantiates it.
The instance in `cv32e40p_top.sv:165` exists only with FPU=1.

1. **Create `hw/units/custom_cv32e40p/assets/cv32e40p_fpga_clock_gate.sv`**, with the same
   module name and ports and `assign clk_o = clk_i;`.
2. **Swap it in during the fetch.** In `fetch_sources.sh`, after the copy loop (the cwd is
   the unit directory), add `rm -f rtl/cv32e40p_sim_clock_gate.sv` and
   `cp assets/cv32e40p_fpga_clock_gate.sv rtl/`.
3. **Re-fetch:** `make -C hw/units clean_custom_cv32e40p && make -C hw/units units`.
4. **Rebuild the core IP.** Its make rule does not depend on `rtl/`, so run
   `make -C hw/xilinx clean_ips/custom_cv32e40p.xci`, then `make xilinx`.
5. **Check timing.**
   - The hold endpoints into the core are gone.
   - clk_20 WHS ≥ 0.
   - One BUFG fewer.
   - No TIMING-14.
6. **Check on the board.**
   - `hello_world` reaches `_exit_wfi_ok`.
   - `ae_opt` gives 167,232.
   - Optional: `interrupts`.

Results in the Log (2026-09-25). The owner had decided on 2026-09-24 not to do
this for the DDR3 (Stage 1) side, then reversed that and had it done here and
in `~/simplyv_ddr`.

### Step 1 — Baseline on the clean tree

`make xilinx`, `ae_opt`. This is the control for every Stage 2 number, measured on
exactly the static SoC the co-processor is added to.

### Step 2 — Core APU patch + echo co-processor

**The patch.** `hw/units/custom_cv32e40p/assets/simplyv_coproc_apu.patch`, applied in
`fetch_sources.sh` after the copy loop with `patch -p1 --batch --forward -d rtl`. The
script exits on failure (CRC-32 precedent in `~/Simply-V`). Since 2026-11-01 the same
change is three commits in the fork `mzahorodniuk/cv32e40p` (tag
`simplyv-v1.8.3-coproc1`), which `fetch_sources.sh` clones; the patch file is gone (§6).
It changes:

| File | Change |
|---|---|
| `cv32e40p_top.sv` | `parameter COPROC=0`; APU ports; a `coproc_gen` branch (pass-through, no clock gate) |
| `cv32e40p_core.sv:127` | `APU = (FPU==1 \|\| COPROC==1)`; pass `COPROC`/`APU` down |
| `cv32e40p_ex_stage.sv:330` | `if (FPU==1)` → `if (APU==1)`; `fpu_fflags_we_o` only with FPU |
| `cv32e40p_controller.sv:1372` | `FPU &&` → `APU &&` in the jalr-dependency stall (**required**) |
| `cv32e40p_decoder.sv:1576-1629` | custom-0 under `COPROC`: `apu_en`, `apu_lat=2'h3`, `apu_op=funct7[5:0]`, rs1/rs2 used; **`regfile_alu_we` stays 0** (as for FP ops: the APU write-back writes rd and the dispatcher tracks the hazard; setting it would forward a stale EX result); funct3≠0, funct7[6] or rd=x0 → illegal (and not dispatched) |

**Wiring.**
- `custom_top_wrapper.sv` gets APU ports and `COPROC=1`, and the IP is repackaged.
- `rv_socket.sv:175-233` carries an APU bundle, tied off for the other cores.
- `simplyv.sv` instantiates `nn_coproc_top`.
- New RTL goes under `hw/xilinx/rtl/coproc/` and into `add_xilinx_sources.tcl`.

**Echo RM.** INFO returns its magic, and op 0x3F returns `a+b` after N cycles.

**Verilator.**
- Lint the *patched* `rtl/` (port `~/Simply-V/hw/units/custom_cv32e40p/lint.sh`).
- Integration testbench: `cv32e40p_top(COPROC=1)` + shim + echo RM + a 1-cycle memory.
- Tests:
  - dependent use of rd;
  - `jalr` through rd;
  - rd=x0 traps;
  - an IRQ during WAIT;
  - a debug request during an op;
  - `CV32E40P_ASSERT_ON`.

### Step 3 — Exporter, RM RTL, unit testbench

**Exporter.** `sw/host/rm_common.py`, run with `~/.venvs/ml`. It
reuses `build()`/`int_forward()`, plus the `c_array`/`check_against_header` helpers
from Stage 1's `sw/host/ae_ride_ref.py` (~/simplyv_ddr_nexys).
- **Writes:**
  - `hw/xilinx/rtl/coproc/rm_<x>/nn_weights_pkg.sv` (localparam arrays, input reciprocal,
    RM_ID, CRC);
  - simulation golden vectors;
  - `golden_rm_<x>.h`.
- **Asserts:**
  - RM_A equals `weights_i12.h`;
  - weights fit 12 bits;
  - the accumulator fits int32;
  - L3 fits int16.
- **RM_B:** a second same-shape `.pt`, re-quantized to int12. The owner picks the source;
  the default suggestion is `daeparam_int10.pt`.

**RTL.**
- `nn_rp.sv`: command decode, feature registers, sequencer.
- `nn_datapath.sv`: `N_MAC` = 8 output-stationary DSP lanes, weight banks by `o mod N`,
  a shared requant unit.
- Weights are constant arrays with `(* rom_style="distributed" *)`. Estimate: about 220
  MAC cycles + about 90 requant cycles per window.

**Unit testbench (Verilator/C++).**
- Golden windows, all 2,166 hop-104 feature vectors, random vectors, rounding ties.
- Negative tests: unknown op, decouple, timeout.

### Step 4 — Static co-processor on the board (first Stage 2 result)

- Build without DFX, with RM_A.
- `sw/SoC/examples/ae_coproc`: `extract_features()`, then WRF2 ×11 + RUN + WAIT. It
  compares against `golden.h` and against the CPU's `infer()` in the same run.
- Record: inference cycles against 63,813; total against 167,232 and 176,769;
  utilization of the co-processor.

### Step 5 — NNMEM

- A new MBUS range, e.g. `NNMEM` at `0x0005_0000`, 32 KiB. It needs a peripheral class
  and a factory entry (legal names: `config/simply_config/buses/mbus.py`).
- `axi_bram_ctrl` on port A, and an inferred true-dual-port RAM (UG901 template) with
  port B to the shim/RP.
- RUN reads the features from NNMEM and writes recon there.

### Step 6 — Shim hardening

- The VIO gets `C_NUM_PROBE_OUT 3`; `probe_out2` is the decouple bit.
- While decoupled:
  - RP `cmd_valid`/`en`/`we` are forced to 0 and `rst_n` is held low;
  - the shim answers `ERR_DECOUPLED`.
- A timeout counter.

### Steps 7-8 — Pblock and DFX build

**Pblock** (`hw/xilinx/synth/constraints/nn_rp_pblock.xdc`, only with `DFX=1`):
- one full-height stripe in one clock region, about 800-1,000 slices + 1 DSP column;
- region taken from where step 4 placed the co-processor;
- not over the config/ICAP/BSCAN sites;
- `SNAPPING_MODE ON` and `RESET_AFTER_RECONFIG true` (7-series needs full clock-region
  height);
- sized for the later feature ops (about 3k LUT).
- Step 11 widened the Arty's stripe from X36-X55 (1,000 slices) to X36-X61 (1,300 slices,
  5,200 LUT): RM A with the feature unit did not pack into 1,000 slices.

**Project-mode DFX** behind `DFX=1` in `build_bitstream.tcl`:
- Lint and elaboration run first; then `dfx_setup.tcl`.
- `dfx_setup.tcl` sets `PR_FLOW 1`, creates `create_partition_def nn_pd -module nn_rp`,
  the RMs, 3 `create_pr_configuration`s, and the child runs `impl_b`/`impl_g`.
- `pr_verify`.
- No ILA inside the RP.

### Step 9 — Swap on the board

- **Script.** `program_partial.tcl` + `make program_partial RM=<a|b|grey>`: decouple = 1
  → program the partial → decouple = 0.
- **Test.** OpenOCD is stopped, and the CPU keeps running while the device loop prints
  RM_ID + score.
- **Record:**
  - partial sizes;
  - JTAG load time;
  - static vs RP area;
  - cycles per RM.

### Step 9b — Re-check after the clock-gate fix

Steps 4, 5 and 9 closed functionally but not in timing (hold into the core through
the simulation clock gate). Step 0 removed that gate, but was only checked on the
echo-RM build. Rebuild `DFX=1 NN_RMS="a b"`, check WHS ≥ 0 in all three runs and
`pr_verify`, then repeat `ae_coproc` and the `coproc_loop` swap on the board.

### Step 12 — AXI front-end (NNCTL)

The APU path needs the CV32E40P patch. Every other core (Ibex, PicoRV32,
MicroBlaze-V, CVA6) reaches the co-processor over the bus instead.

- **`coproc/nn_coproc_axi.sv`**: an AXI4 slave on MBUS (`NNCTL_0`, 4 KiB at
  `0x0006_0000`) that turns bus accesses into shim requests. Register map (words):

  | offset | access | meaning |
  |---|---|---|
  | 0x000 | RW | ARG_A |
  | 0x004 | RW | ARG_B |
  | 0x008 | R | RESULT of the last write-issued op |
  | 0x00C | R | STATUS: {in flight, ...} |
  | 0x100 + 4·op | R | issue `op(ARG_A, ARG_B)`; the read returns the result |
  | 0x200 + 4·op | W | issue `op(ARG_A, wdata)`; the write response comes after the answer; result in RESULT |

  Every access is answered in bounded time: the shim's timeout bounds each op.
- **`coproc/nn_coproc_arb.sv`**: two requesters (core APU, NNCTL) share the shim, one
  op in flight, round robin. The RP and its ports do not change, so every RM and
  partial works unchanged.
- **Software.** `nn_coproc.h` gets an AXI back-end with the same calls. `ae_coproc_axi`
  runs the golden windows through NNCTL.
- **Other core.** Build with `CORE_SELECTOR=CORE_IBEX` (APU tied off in `rv_socket`),
  and run `ae_coproc_axi` there.
- **Record:** cycles per op and per inference, APU vs AXI; area of NNCTL.

### Step 13 — RM C: another network shape

Shows that the RP holds networks of different shapes, not only different weights.

- **Model.** `sw/host/nn_train_arch.py` trains `rm_dae_arch.DAEArch(21-24-12-3-12-24-21)`:
  6 layers, a 3-wide latent. Same data and recipe as the reference's DAEParam. The
  exporter quantizes it with the reference's rules (int12 per-row weights, Q30
  multipliers, calibrated activation scales).
- **RTL.** `nn_ae/nn_rp.sv` takes the depth, the widths, the latent layer and its
  width from `nn_weights_pkg`; RM A and B keep their exact behavior. RDO 32..32+N_LAT-1
  is the latent. INFO 4 describes the network shape.
- **Gate.** RM C bit-exact in the unit testbench (dataset + random vectors). DFX
  `NN_RMS="a b c"`: A → C → B → grey → A on the board, bad = 0.

### Step 14 — Nexys A7-100T

Stage 2 needs no DDR3, so the Nexys A7-100T (`xc7a100tcsg324-1`, 63,400 LUT,
135 BRAM36, 240 DSP) can run it too, with room for wider RMs and step 11.

- A separate worktree (IPs are per part), `source settings.sh embedded nexys_a7_100t`.
- A per-part Pblock file: the 100T's clock regions differ.
- DFX build, then the `coproc_loop` swap test on the Nexys. Record area and timing
  next to the Arty.

### Step 11 — Feature extraction in the RM (Nexys first)

Feature extraction is 99.5 % of a window once inference is on the co-processor
(`STAGE2_RESULTS.md` §6). Step 11 moves it into the network RM, next to the network.
Owner decisions (2026-10-03): the Nexys A7-100T first (worktree
`~/riscv_co-processor_nexys`, branch `step11`); the Arty later, if it fits. Input only
from NNMEM (FWIN), no per-sample op. FFIN may chain into the inference.

- **Ops.** A whole window is `FCLR; FWIN addr,208; FFIN 1,dst; WAIT` → score.
  - FCLR clears the accumulators and the sample count.
  - FWIN reads `int16[n][3]` (4-byte aligned) over port B, one word per cycle, and
    answers when the reads are done (~3n/2 cycles; the shim timeout is 4,096). It
    accumulates, so a window may come in pieces.
  - FFIN needs exactly 208 samples (`NN_ERR_ARG` otherwise). It answers at once and
    runs in the background; WAIT waits for it. With a = 1 it continues as `RUN 0,b`.
  - RDO 64+i reads feature i; CAPS bit 1 says the RM has the feature ops.
  - The shim, the greybox and the echo RM are unchanged (UNSUPPORTED / NO_RM).
- **RTL.** `nn_ae/nn_feat.sv`, instantiated by `nn_ae/nn_rp.sv`, so every network RM
  has it (the features do not depend on the model).
  - Accumulate: 6 MACs (Σx², Σy², Σz², Σxy, Σxz, Σyz, 48 bits), 3 sums, min, max and
    peak per axis.
  - Finalize: one multiplier, one 48-bit digit-recurrence isqrt, one 14-step divider.
    `T = 208·Σa²`, `V = max(T − s², 0)`, `rms = div_n(isqrt(T))`,
    `std = div_n(isqrt(V))`, `mean = div_n(s)`; `corr = 0` if `den = 0`, ±16384 if
    `|num| ≥ den`, else `floor(|num|·2^14/den)` with the sign. Results are cast to
    int16 like C.
  - Bit-exact with `extract_features()` and `lib/fixed_features.py` (all values
    < 2^47).
- **Vectors.** `rm_common.py` also writes `fvectors_<x>.txt`: raw window, 21
  features, score. All 2,166 dataset windows plus edge windows (full-range random,
  −32768 samples, constant axes, ±1 correlation).
- **Software.** `ae_feat` / `ae_feat_axi` (golden windows in NNMEM, checked against
  `golden.h`, the RM's golden table and, for RM A, the CPU in the same run);
  `coproc_loop` with `FEAT=1` for the swap test.
- **Gate.** Unit testbench bit-exact for A, B, C; DFX build on the Nexys with timing
  met and `pr_verify`; `ae_feat` / `ae_feat_axi` PASS for A, B, C; swap test
  A → C → B → grey → A with the feature loop, bad = 0.

### Step 15 — RM H: the network from hls4ml (Nexys)

Owner decisions (2026-10-11): less hand-written RTL in the thesis. Staged: stage 1
generates the network and the score with hls4ml + Vitis HLS; stage 2 moves the feature
extraction into HLS too, leaving a thin RTL wrapper. Model: RM A's float model
(`daeparam_fhi.pt`), post-training quantised by hls4ml (`ap_fixed`), so H is not
bit-exact with A; the HLS C model is H's reference. Nexys only (branch `step15-hls4ml`).
A larger Pblock is acceptable (owner).

- **Tools.** hls4ml 1.3.0 in its own venv `~/.venvs/hls4ml` (Python 3.12, torch 2.14.0
  CPU, numpy, scipy, tqdm, matplotlib); Vitis HLS 2024.2 (`vitis_hls`).
- **Generator** `sw/host/rm_q_hls.py` (reuses the writers of `rm_common.py`):
  - types: input and output `ap_fixed<16,2>` (= the Q2.14 codes, no input scaling),
    16-bit weights (`AP_RND_CONV`) and activations, integer bits from the dataset;
    accumulators from a no-overflow bound + 6 guard bits;
  - accuracy gate: per-ride healthy/faulty separation must hold;
  - reference: `hw/xilinx/hls/nn_top_tb.cpp` (g++) over dataset, random and edge
    features, checked against hls4ml's `predict()`; writes `vectors_h.txt`,
    `fvectors_h.txt`, `golden_rm_h.h`, `rm_h/nn_weights_pkg.sv` (RM_ID, CRC, shape;
    N_LAT = 0, N_MAC = 0);
  - `--synth`: Vitis HLS C simulation (against the g++ results) and synthesis of
    `hw/xilinx/hls/nn_top.cpp` (hls4ml network + score), Verilog with inlined ROMs into
    `rm_h/hls/`; hls4ml's DATAFLOW pragma removed (one window at a time).
- **RTL.** `nn_hls/nn_rp.sv`: the ops, NNMEM access and `nn_feat` of `nn_ae/nn_rp.sv`;
  network and score are the HLS core `nn_top` (ap_ctrl_hs). RDO 32.. answers
  NN_ERR_ARG. An `rm_<x>/hls/` directory selects it in the build and the testbench.
- **Floorplan.** `nn_rp_pblock_xc7a100t_wide.xdc` (clock regions X1Y0-X1Y2) with
  `NN_PBLOCK=wide`; without it the floorplan is unchanged.
- **Build.** `DFX=1 NN_RMS="a b c h" NN_PBLOCK=wide make xilinx`.
- **Stage 2: the features in HLS** (2026-10-19, owner: less hand-written RTL, new
  features by editing C++). `hw/xilinx/hls/feat/feat_top.cpp` ports
  `extract_features()` (`ae_kernel.h`): one `ap_ctrl_hs` kernel with static sums and an
  `op` (CLR, WIN, CLR | WIN, FIN). WIN reads `(3n+1)/2` words from an `ap_fifo` at
  II = 1 (a window may come in pieces); FIN computes the 21 features (24-step square
  roots, a 15-step restoring division for the correlations) and writes each one as soon
  as it has it, `{index, value}` on a second `ap_fifo`. `feat_top_tb.cpp` checks every
  window of `fvectors_a.txt` as one WIN of 208 and as two of 104.
  `rm_q_hls.py --feat` runs Vitis HLS and copies the Verilog to
  `coproc/feat_hls/`, next to the thin wrapper `nn_feat_hls.sv`: module `nn_feat` with
  `nn_feat.sv`'s ports (so neither `nn_rp.sv` changes), an 8-deep skid FIFO in front of
  the stream, a pending FCLR folded into the next WIN, the feature stream registered onto
  the feature port. `FEAT=rtl|hls` picks the unit in `rm_files.mk`,
  `add_xilinx_sources.tcl` and `dfx_setup.tcl` (default `hls` since its board gate passed; `FEAT=rtl` keeps `nn_feat.sv`).
  Planned as one 336-bit `ap_vld` feature output; the stream replaced it because the
  output register, a local copy and the wrapper's latch cost about 1,000 FF and kept the
  21 write-back cycles after FIN.

### Step 16 — Ethernet management (Nexys)

Owner request (2026-10-15): run the system without the host's USB link. A WIZnet W5500
module on Pmod JA is cabled to the host's second NIC `enp2s0`. The full bitstream still
comes over USB-JTAG (later QSPI flash); everything after that goes over Ethernet.

- **Wiring** (found by the bring-up pin probe; the owner's list counted the header
  the other way): JA1 C17 = SCLK, JA2 D18 = SCS, JA3 E18 = MOSI, JA4 G17 = MISO. RST and
  INT are not wired: soft reset (MR.RST) and polling.
- **Network.** Point-to-point, host `192.168.50.1/24` on `enp2s0`, board `192.168.50.10`,
  MAC `02:00:00:50:00:10`. No authentication: the link is not routed.
- **Management controller** (static, `clk_50`, reset only by the MMCM lock, so it survives
  SoC resets and swaps): PicoRV32 (`hw/units/custom_picorv32/rtl/picorv32.v`) with its own
  BRAM and firmware (`sw/mgmt/`), a W5500 SPI frame engine, an ICAPE2 write port, an AXI
  master on MBUS, a tap on the SoC UART, and registers for core hold (`fetch_enable_i`),
  SoC reset and RP decouple (ORed with the VIO, so the USB flow keeps working).
- **Ports.** TCP 5001: the UART, both ways. TCP 5000: framed commands (memory read/write,
  core hold/release, SoC reset, decouple, ICAP load).
- **Host.** `sw/host/board_w5500.py`: `uart`, `run <example>`, `peek`/`poke`, `swap <rm>`,
  `swap_sequence`.
- **Order.** Standalone bring-up design (ping, SPI rate sweep) → controller in simulation
  → standalone controller on the board → full DFX build with the controller.
- **Later.** Full bitstream into QSPI flash over Ethernet + IPROG (needs JP1 on QSPI);
  GDB over Ethernet (OpenOCD `remote_bitbang` to a fabric TAP driver).

### Step 17 — Sensor DMA (Nexys)

Owner request (2026-10-15): stream a 3-axis SPI sensor straight into NNMEM. Today the
CPU copies every 208-sample window into NNMEM, 5,172 cycles per window against the
co-processor's 1,086 (`doc/STAGE2_RESULTS.md`). With the DMA the CPU only issues
`FCLR; FWIN (×1-2); FFIN; WAIT` when the DMA's interrupt names the latest window.
Owner decisions: the CPU drives the co-processor on the DMA interrupt; the sensor goes
on Pmod JB; the sensor part is not chosen yet, so an STM32 will play it later, sending
the rides of `~/maintenance_prediction`.

- **Sensor contract** (the in-FPGA emulator, the STM32 and a later real part all obey
  it; LSM6DSO/ISM330 layout, ±2 g = 0.061 mg/LSB ≈ Q2.14, 208 Hz, the rate the rides were
  recorded at; the runs of steps 17-19 played them at 416 Hz, twice real time):
  - pins: JB1 CS_n, JB2 MOSI, JB3 MISO, JB4 SCLK, JB7 DRDY (active high, **latched**
    as the LSM6DSO's default: high from a new sample until a read of the output
    registers 0x28..0x2D starts; step 19, it was one pulse per sample in step 17);
    GND/3V3 on pins 5/6;
  - SPI mode 0, MSB first, SCLK ≤ 2.5 MHz (div 3 at 20 MHz; the core's Quad SPI of
    step 19 runs at 1.25 MHz);
  - sample read: CS low, `0xA8` (read, auto-increment from 0x28), 6 bytes
    `X_L X_H Y_L Y_H Z_L Z_H` (int16 Q2.14), CS high;
  - identity: `0x8F` → WHO_AM_I `0x6C`.
- **`hw/xilinx/rtl/sdma/sdma_top.sv`** (MBUS, 20 MHz): `mgmt_spi` and `mgmt_axi` from
  step 16, unchanged, as the SPI master and the MBUS master (NNMEM port A; port B is
  the co-processor's). Per trigger (DRDY rising edge, or an internal PERIOD timer):
  read one sample, write it into the even ring at byte 6i as two strobed word writes,
  and with MIRROR also into the odd ring at (i−1) mod L, so windows that start at an
  odd sample are 4-byte aligned there (as `ae_ride_coproc` does in software). Every
  HOP samples (once WIN are in): latch WIN_START / WIN_IDX, set `pend` (IRQ on PLIC
  line 7), count WIN_CNT, and MISSED if `pend` was still set. An AXI error stops the
  DMA (STATUS.err). While EN = 0 the SPI registers pass through, to set up a real
  sensor first. Registers on a new MBUS range `SDMA_0` at 0x70000.
- **`hw/xilinx/rtl/sdma/sens_emu.sv`** (define `SENS_EMU`, on for now): an SPI slave
  for the contract, with a 512-sample FIFO filled through EMU_PUSH by the CPU or by
  the host over Ethernet; DRDY every EMU_PERIOD cycles while the FIFO is not empty
  (an empty FIFO pauses the stream). CTRL.EMU selects the emulator or the JB pins.
- **NNMEM layout** (defaults): even ring 0x50000 (2,048 samples, 12 KiB), odd ring
  0x53000, results and scratch 0x56000-0x57FFF. A window lives 1,840 samples (4.4 s)
  before the DMA laps it.
- **Software.** `sdma.h`/`sdma.c` (setup, pass-through, `sdma_window()`: FWIN from the
  even or the mirror ring, split in two at the wrap); example `ae_stream` (scores each
  window on the interrupt, reports per ride as `ae_ride_coproc`); host
  `sw/host/sdma_feed.py` streams a ride into the emulator FIFO over Ethernet.
- **Sub-steps.**
  - 17a RTL + Verilator bench `hw/sim/sdma/`;
  - 17b config regen (MBUS master + range), SoC wiring, PLIC 7, JB pins, DFX build;
  - 17c software, board run through the emulator over Ethernet;
  - 17d STM32 firmware `sw/stm32_sensemu/` (owner wires JB);
  - 17e (later) a real sensor, once the part is chosen.

### Step 18 — RMs from one Brevitas model through QONNX: FINN (RM F) and hls4ml (RM Q)

Owner request (2026-10-19): use the model workflow of `~/maintenance_prediction`
(Brevitas → ONNX) and generate the co-processor's network from it with FINN and
hls4ml; test the co-processor with every RISC-V core the SoC supports. Owner decisions:
new RMs in the existing shim and RP (same ops and ports, so the examples, swaps,
Ethernet and the sensor DMA are reused); both generators; the current (retrained)
`daeparam_fhi.pt` as the float model; cores CV32E40P (APU and NNCTL), Ibex, PicoRV32
and MicroBlaze-V (NNCTL). The owner is away during the step: open questions are decided
here and logged in §6.

- **Model** (`~/maintenance_prediction`, venv `~/.venvs/quant`: brevitas 0.13.4, qonnx 0.4.0).
  `lib/qmodel.py` (`QDAEParam`): every scale a power of two, zero point 0, so each
  tensor is a plain fixed-point number for both tools; activations round with FLOOR,
  which QONNX, hls4ml (`AP_TRN`) and FINN agree on (ROUND ties would differ).
  Q2.14 in and out (16 bit, constant scale 2^-14), int8 per-tensor weights, int32
  biases, uint8 after ReLU, int8 latent. `scripts/fpga_qonnx.py`: calibration, QAT
  (as `cpu_tvm.py`: FHI healthy rides 1-7, 30 epochs, lr 1e-4, seed 0,
  deterministic), QONNX export and cleanup, checks, golden. `lib/qonnx_int.py`: the
  integer forward pass of the QONNX file (onnx + numpy), checked against QONNX's own
  execution in float64; every generator's golden comes from it.
- **Files here.** `sw/host/models/daeparam_fhi_2026-10-16.pt` (snapshot of the float
  model, sha256 `d3690fdd…`), `sw/host/models/qonnx/` (`daeparam_fhi_w8a8.qonnx`,
  `qat_state.pt`, `golden_w8a8.npz`). The generators read these committed files, so a
  re-run of the QAT cannot shift a golden.
- **RM Q.** hls4ml 1.3.0 from the QONNX file (`rm_q_hls.py --qonnx`), the same
  `nn_top.cpp` (score) and `nn_hls/nn_rp.sv` as RM H.
- **RM F.** FINN v0.10.1 (Docker, Vivado/Vitis HLS 2022.2; `~/finn`), build in
  `hw/xilinx/finn/`; FINN's thresholds are moved by half a step for FLOOR. The stitched
  design is plain Verilog in `rm_f/finn/`, wrapped by `nn_finn/nn_rp.sv` (AXI-Stream in
  and out, score in the wrapper).
- **Cores.** New Verilator bench `hw/sim/coproc_soc` (CV32E40P, Ibex, PicoRV32 running
  firmware against NNCTL/NNMEM and an RM); a DFX build per core on the board.
- **Sub-steps.** 18a model and QONNX; 18b RM Q; 18c FINN flow; 18d RM F; 18e software
  (RM table, PicoRV32 without Zicsr); 18f multi-core bench; 18g CV32E40P board;
  18h Ibex, PicoRV32, MicroBlaze-V boards and results.

### Step 19 — The core reads the sensor (Nexys)

Owner request (2026-10-19): less custom hardware in the sensor path. The sensor DMA
(`sdma_top.sv`, step 17) leaves the default build; the RISC-V core reads each sample
through a Xilinx AXI Quad SPI on PBUS when the sensor's DRDY interrupts it, and writes it
into the same NNMEM ring (same layout and mirror). Every HOP samples it issues
`FCLR; FWIN; FFIN 1; WAIT` as before. Expected cost at 416 Hz: a few % of the core,
against step 17's 3.4 % (Q11; at the real 208 Hz both halve). Owner decisions: the Quad SPI on PBUS; the emulator
stays, as a test-only MBUS slave at 0x70000; the DMA is kept behind a define, off by
default. Done together with step 15 stage 2 (`FEAT=hls`).

- **Quad SPI** (`hw/xilinx/ips/embedded/xlnx_axi_quad_spi`, axi_quad_spi 3.2): standard
  mode, AXI-Lite, master, one SS, 16-byte FIFOs, no STARTUP; `ext_spi_clk` = the PBUS
  clock (10 MHz), `C_SCK_RATIO` 8 → 1.25 MHz (the emulator oversamples SCLK in the
  20 MHz clock of another domain; 7 bytes take 45 µs of the 4.8 ms between samples at 208 Hz).
  PBUS range `SPI` 0x20800 (7 address bits), peripheral class `spi.py`, PBUS 6 masters.
  Its interrupt is not used.
- **Sensor pins and DRDY** (`simplyv.sv`, without `SDMA`): the Quad SPI goes to Pmod JB
  or to the emulator (its CTRL.EMU); DRDY (JB7 or the emulator's), synchronised into the
  PLIC clock, is PLIC line 7, level: the sample read clears it. The MBUS config is
  unchanged (6 × 8): without `SDMA` the `SDMA_MASTER` slot is tied idle.
- **Emulator slave** `hw/xilinx/rtl/sdma/sens_emu_regs.sv` (`SENS_EMU`): `sens_emu` at
  `SDMA_0` with `sdma_top`'s offsets (CTRL EN/EMU, STATUS magic 0x5345, SAMPLE_CNT, the
  push registers and window), plus EMU_OVR (0x90): samples it released over one the core
  had not read. `sdma_feed.py` feeds it unchanged.
- **Defines** (`verilog_defines.tcl`): `SDMA=1` builds the DMA (step 17) instead;
  `SDMA_JB` is now `SENS_JB` (env `SDMA_JB=0` still works); `SENS_EMU` as before.
- **Software.** `nn_ring.h` (ring arithmetic and the window issue, shared with `sdma.h`);
  `sens.h`/`sens.c` (Quad SPI setup, WHO_AM_I, `sens_read_xyz()`, `sens_ring_put()`,
  the emulator's registers); example `ae_stream_cpu` (as `ae_stream`, but the DRDY
  handler reads and stores every sample and scores a window every HOP), run with
  `sdma_feed.py --elf`.
- **Sub-steps.** 19a RTL + config + simulation (`hw/sim/sens_emu`); 19b software; 19c
  the `SDMA=0` build on the board (`build_nexys_senscpu`) and the `SDMA=1` build.

### Step 20 — Clean-up (Nexys)

Owner request (2026-10-20): delete the RTL and software of earlier steps that the
system no longer uses. Owner decisions: the hand-written RMs A, B, C and the echo RM go
(the RP keeps hls4ml H and Q, FINN F and the greybox); the sensor DMA goes completely
(Strategy 2, the core reading the sensor, is the only sensor path); simulations only, no
new bitstream for now. Second round, same day: the sensor emulator goes too (the
infrastructure for a real sensor stays: Quad SPI, JB pins, DRDY on PLIC 7, the `sens`
driver, `nn_ring.h`), and RM H (the float model through hls4ml, the old workflow): the
RP holds RMs Q and F from the one Brevitas QONNX model, and the greybox. The kept builds
and the logs in `doc/figures/data/` stay as the record of the earlier results.

### Step 10 — Evaluation and results

Runs last (after 12-14). Questions first; then each question gets one test and one
number, table or plot. The questions, the tests and the results are in
`doc/STAGE2_RESULTS.md`, with its figures in `doc/figures/`.

- `doc/STAGE2_RESULTS.md`, in the form of `STAGE1_RESULTS.md`.
- Comparison columns: all-BRAM CPU | Stage 1 system | Stage 2 RM_A/RM_B.
- Rows:
  - cycles/window (feature/inference split);
  - speed-up;
  - smallest real-time hop;
  - area;
  - partial size;
  - reconfiguration time.

---

## 4. How to build and run

```bash
# every new shell
source /tools/Xilinx/Vivado/2024.2/settings64.sh
export PATH=/opt/riscv32/bin:$PATH
cd ~/riscv_co-processor && source settings.sh embedded arty_a7_35t
export IP_SYNTH_JOBS=4                          # 4-core machine
# With 16 GB and VS Code servers running, `make xilinx` (6 parallel IP syntheses by
# default) ran out of memory; MAX_VIVADO_INSTANCES=1 IP_SYNTH_JOBS=1 keeps one Vivado

make config                                      # regenerate from CSVs
make xilinx                                      # units + config + IPs + bitstream
make -C sw/SoC lib && make -C sw/SoC/examples/hello_world

make -C hw/xilinx program_bitstream
pkill -x hw_server                               # frees the JTAG cable; never pkill -f
make -C hw/xilinx openocd_run                    # background; wait for "Listening on port 3004"
make -C hw/xilinx gdb_run EXAMPLE=hello_world    # loads, runs to _exit_wfi_ok / _exit_wfi_error
```

Known quirks (carried over from Stage 1):

- **`.bss` is not zeroed** (no `.bss` output section, no clear loop in `startup.s`).
  Initialize every C global explicitly. Do not fix this framework bug unless it blocks
  the work.
- **Line endings.** The device prints `"\n\r"`.
- **Submodule.** `sw/SoC/lib/tinyio` must be checked out:
  `git submodule update --init sw/SoC/lib/tinyio`.
- **Two boards.** To run OpenOCD on both at once, give the second one its own port:
  `make -C hw/xilinx openocd_run GDB_PORT=3014` and `gdb_run GDB_PORT=3014`.
  `pkill -x openocd` stops both boards' OpenOCDs; `kill <pid>` stops one.
- **`program_bitstream` hangs** at `program_hw_devices` while OpenOCD holds the cable.
  Run `pkill -x openocd` first. If `hw_server` survives `pkill -x hw_server`, use
  `pkill -KILL -x hw_server`. Right after killing OpenOCD it can also fail with
  `cs_server initialization`; wait a few seconds and retry.
- **`screen` on the UART.** The owner may keep `screen /dev/ttyUSB1 9600` attached. Do not
  kill it; read it with `screen -S <pid> -X hardcopy <file>`.
- **Generated HLS header.** A build rewrites
  `hw/units/custom_hls_conv_hbus/.../xkrnl_conv_hbus_hw.h`. Revert it with
  `git checkout -- hw/units/custom_hls_conv_hbus` and never commit it.
- **`bram_u_1` warnings.** `simplyv.sv` always instantiates `bram_u_1`; the "BlackBox
  bram_u_1 unconnected pin" critical warnings are harmless.
- **AxCACHE loop.** The core's AXI bridge still has the loop that sends AxCACHE = 0000
  (`custom_axi_from_mem`). It is harmless without a cache.

### Over Ethernet (step 16, Nexys)

The board is reached at `192.168.50.10` through the W5500 on Pmod JA and the host's
`enp2s0` (`192.168.50.1/24`, NetworkManager profile `fpga-mgmt`). The full bitstream
still goes in over USB-JTAG once (`board_jtag.sh program`); everything after that can go
over Ethernet, with no OpenOCD or hw_server running. There is no authentication: the
link is point to point.

```bash
N="python3 sw/host/board_w5500.py"
$N info                                   # controller up? SPI setting, CTRL, STATUS
$N run sw/SoC/examples/ae_feat/bin/ae_feat.elf --out ae_feat.log
                                          # hold the core, load, verify, release, follow
                                          # the UART until _exit_code; exit status = main's
$N uart --out uart.log                    # the UART (TCP 5001), with the backlog of up to
                                          # 4 KB kept while nobody was connected
nc 192.168.50.10 5001                     # the same, raw, both ways
$N swap hw/xilinx/build_nexys_mgmt/impl_h/nn_coproc_u_nn_rp_u_rm_h_partial.bit
                                          # ICAP load, decoupled around it; RM_ID after
$N swap_sequence 30 <partial.bit>...      # like board_jtag.sh swap, [SWAP] lines
$N peek 0x50000 8 | $N poke 0x50000 1 2   # MBUS words (BRAM_0 0x0, NNMEM 0x50000, NNCTL 0x60000)
$N rm                                     # RM_ID through NNCTL
$N hold | $N release                      # core quiesced and held in reset / released
$N socreset                               # reset everything but the controller (a stuck
                                          # bus, without the USB cable); core held after
$N speed 4                                # TCP into the controller, MB/s

# The default build since step 20: RMs Q, F + greybox (wide Pblock is the default)
DFX=1 make xilinx                                    # = NN_RMS="q f" NN_PBLOCK=wide

# The feature unit (Vitis HLS kernel, step 15 stage 2)
python3 sw/host/rm_q_hls.py --feat           # csim against fvectors_q.txt, Verilog to coproc/feat_hls
make -C hw/sim/coproc_rm NN_RM=q                  # q or f

# The sensor (step 19): the core reads it on Pmod JB through the Quad SPI
make -C sw/SoC/examples/ae_sensor [DFLAG="-O2 -g -DHOP=1 -DDURATION_S=60"]

# Step 18: RMs F (FINN) and Q (hls4ml) from the Brevitas QONNX model
~/.venvs/quant/bin/python -m scripts.fpga_qonnx --model <pt> --out <dir>   # in ~/maintenance_prediction
~/.venvs/hls4ml/bin/python sw/host/rm_q_hls.py --synth             # RM Q (QONNX, default)
hw/xilinx/finn/run.sh && ~/.venvs/ml/bin/python sw/host/rm_f_finn.py --rm f
make -C hw/sim/coproc_rm NN_RM=f; make -C hw/sim/coproc_soc all-cores  # sim, 3 cores
CORE_SELECTOR=CORE_IBEX DFX=1 NN_RMS="f q" NN_PBLOCK=wide make xilinx  # other cores
make -C sw/SoC lib CORE=picorv32; make -C sw/SoC/examples/<ex> CORE=picorv32
```

- **New firmware without a new implementation:** `make -C sw/mgmt`, then
  `hw/xilinx/mgmt/fw_update.sh hw/xilinx/build_nexys_mgmt` writes
  `impl_1/simplyv_fw.bit` (updatemem with the build's `mgmt_ram.mmi.rpt`); program that.
  The partials stay valid.
- **Simulation:** `make -C hw/sim/mgmt` (the firmware on the controller against a W5500
  model), `make -C hw/sim/mgmt SPI=10000` at 25 MHz SCLK.

#### LiteEth variant (`MGMT_LITEETH=1`, branch `nexys-liteeth`)

The same management block on the board's own RJ45 (LAN8720A RMII PHY) with a generated
LiteEth core in place of the PicoRV32, its firmware and the W5500: MAC, ARP, IP, ICMP,
UDP and Etherbone (bus access over UDP) in hardware. `rtl/mgmt/eth_mgmt_top.sv` keeps
`mgmt_top`'s control ports and CPU address map (system registers, `mgmt_uart`, the
ICAP, `mgmt_axi` onto MBUS), so `simplyv.sv` wires both alike; Etherbone is the bus
master. `192.168.50.20`, UDP 1234 (not .10: both builds can share the subnet).

```bash
# Build: the default DFX design with the LiteEth block at 40 MHz (MBUS_40, the
# Nexys A7-100T default of settings.sh since 2026-11-16); no sw/mgmt firmware needed.
# The current bitstreams are build_nexys_40mhz (hw/xilinx/build_nexys_40mhz.sh)
MGMT_LITEETH=1 DFX=1 VIVADO_JOBS=3 XILINX_PROJECT_BUILD_DIR=$PWD/hw/xilinx/build_nexys_40mhz make -C hw/xilinx
E="python3 sw/host/board_liteeth.py"            # board_w5500.py's commands, over Etherbone
$E info | $E run <elf> --out log | $E uart | $E swap <partial.bit> | $E peek/poke | $E speed
make -C hw/xilinx/liteeth gen              # regenerate gen/liteeth_core.v (pinned LiteX 2026.08)
make -C hw/xilinx/liteeth sim_mgmt         # eth_mgmt_top: frames in, MBUS, ICAP, UART loopback
```

```bash
# 40 MHz is the default (Fmax is about 41-42 MHz, STAGE2_RESULTS.md Q14); firmware
# takes the clock from MBUS_FREQ_MHz, so rebuild it after a clock change.
hw/xilinx/test_nexys_40mhz.sh             # every board test of build_nexys_40mhz
# The earlier 20 MHz design (build_nexys_liteeth, same cycle counts):
SIMPLYV_MAIN_CLOCK=MBUS_20 source settings.sh embedded && make -C config
MGMT_LITEETH=1 DFX=1 XILINX_PROJECT_BUILD_DIR=$PWD/hw/xilinx/build_nexys_liteeth make -C hw/xilinx
# A new shell, or `source settings.sh embedded` + `make -C config`, returns to 40 MHz.
# Fmax probe without RTL changes: setup uncertainty on the 20 MHz clock
XDC_EXTRA=$PWD/hw/xilinx/synth/constraints/fmax_mbus_50mhz.xdc ... make -C hw/xilinx
```

- **Address map additions:** ICAP write window `0x1000_1000`–`0x1000_1FFF` and SINK
  window `0x1000_2000`–`0x1000_2FFF` (Etherbone write records use incrementing
  addresses, so one register cannot take a stream). ID reads `"MGEB"`.
- **On the host now:** the core-hold handshake, the ICAP load with decouple and the STAT
  readback, the UART polling (`board_liteeth.py`; `sw/mgmt/main.c` did these on the board).
- **LiteEth limits found in simulation:** a record is buffered whole before it reaches
  the bus, so `etherbone_buffer_depth: 256` (the default 16 hangs on any write record of
  17+ words); one record per packet, at most 255 words. A record with both writes and
  reads hangs the port until the FPGA is reprogrammed (the record receiver never pops
  the return address): `board_liteeth.py` sends them as separate packets and acknowledges
  each MBUS write record with a read.
- **Clocking:** an MMCM cascaded from `clk_50` makes the PHY's 50 MHz REF_CLK (ODDR to
  D5) and the core's RMII clock 54° behind it (`rtl/mgmt/eth_rmii_clk.sv`); RMII I/O
  timing against the forwarded clock in `Nexys-A7-100T-Master-liteeth.xdc`. The W5500
  pins moved to `Nexys-A7-100T-Master-w5500.xdc`; `build_bitstream.tcl` imports one.

---

## 5. Repository rules

- `origin` = `git@github.com:mzahorodniuk/riscv_co-processor.git`. **Never push**; the
  owner pushes.
- Other remotes:
  - `upstream` = HiSA-Team Simply-V;
  - `stage1` = `~/simplyv_ddr` (Stage 1, read-only reference).
- Work on branch `nexys` in `~/riscv_co-processor_nexys` (co-processor, Nexys only);
  `main` is the Arty line. The `nexys` remote is
  `git@github.com:mzahorodniuk/riscv_co-proc_nn.git` (private; `nexys` -> its `main`).
- Local commits are encouraged, one per step or coherent sub-step. Style:
  `[area] Imperative summary` (at most 60 characters). Body: up to 5 one-line `- `
  bullets (at most 72 characters), then `Result: ...` with the hardware result, if any.
  No co-author or tool attribution lines.
- **No co-author, "generated by", or tool attribution lines** in commits or files.

---

## 6. Log

- 2026-11-16 — **40 MHz is the default.** `settings.sh` picks MBUS_40 on the Nexys
  A7-100T (MBUS_20 on the other boards; `SIMPLYV_MAIN_CLOCK` still overrides), the
  configs are regenerated (`MBUS_FREQ_MHz 40`, `MAIN_CLOCK_FREQ_MHZ 40`, the MBUS ranges
  of `memory_map.csv`), and the library, `hello_world`, `ae_sensor` and `ae_loop` are
  rebuilt for it. The board runs `build_nexys_40mhz`; `build_nexys_liteeth` stays as the
  20 MHz design. Results measured earlier at 20 MHz keep their cycle counts.

- 2026-11-16 — **The SoC at 40 MHz.** The main clock was 20 MHz only because SimplyV
  sets `MAIN_CLOCK_DOMAIN,MBUS_20` for embedded boards. `xlnx_clk_wiz` got a 40 MHz output
  (CLKOUT4, /25), `sys_master.sv` a `40` case with its reset synchroniser, `env.py`
  `MBUS_40`; `settings.sh` keeps MBUS_20 unless `SIMPLYV_MAIN_CLOCK` names another, and
  then also moves the main-clock ranges of `config_mbus.csv` (PBUS stays at MBUS_10).
  `build_bitstream.tcl`: `VIVADO_JOBS` (`launch_runs -jobs`, default 1) and `XDC_EXTRA`
  (extra constraint files). `ae_sensor` / `ae_loop` take the core clock from
  `MBUS_FREQ_MHz`; `campaign_speedup_report.py --mhz`.
  - Fmax probes (setup uncertainty on clk_20): 40 MHz met (+0.90 ns), 50 MHz not
    (−5.1 ns after physopt). Worst path: debug module SBA → crossbar → DM memory → CSRs.
  - `build_nexys_40mhz`: WNS +1.053 ns in all three runs, WHS ≥ +0.035 ns, `pr_verify`
    passes.
  - **Board** (`hw/xilinx/test_nexys_40mhz.sh`): program, ping 0.48 ms, IDs, Hello
    World, Etherbone 8.66 MB/s, swaps 328 / 304 ms; campaign N = 10, RM Q and F, 80 of 80
    PASS with the same cycle counts as a 20 MHz run of `build_nexys_liteeth` (80 of 80),
    so windows/s double (RM Q APU 59,613); `ae_sensor` RM Q / F × hop 104 / 1 all PASS,
    20 of 20 rides, 0 overruns, core load 2.37 % / 2.82 %; `ae_ride` hop 104 PASS.
    Data `doc/figures/data/clk40_nexys/`; results `STAGE2_RESULTS.md` Q14.
  - The default stays 20 MHz (configs regenerated, identical to before).

- 2026-11-13 — **The sensor rate corrected to 208 Hz.** The rides were recorded at
  208 Hz; the Nucleo, the docs and every real-time figure said 416 Hz. Data, models,
  goldens, weights and bitstreams unchanged. `sw/stm32_sensemu` `ODR_HZ=208` (flashed);
  `campaign_speedup_report.py` `CLK / 208` (perf tables regenerated: C_s = 96,154 cycles,
  every co-processor core at hop 1, CPU alone hop 2-4). In `maintenance_prediction`,
  `get_slice_envelope` now says `fs = 208, fc = 52` (same Wn = 0.5, same coefficients).
  - **Board** (`build_nexys_liteeth`, `ae_sensor`, STM32 on JB): RM Q and RM F at hop 104
    and hop 1, all 20 rides at 208 Hz, 0 overruns, rides separated, PASS in all four;
    core load 3.08 % / 3.98 % (Q), 3.08 % / 4.03 % (F). Logs
    `doc/figures/data/ae_sensor_nexys_*_208hz.*`; results in `STAGE2_RESULTS.md` Q13.
  - The step 17-19 logs (played at 416 Hz) stay as the raw record; their loads are
    quoted halved for 208 Hz.

- 2026-11-01 — **The core patch moved into a fork.** `simplyv_coproc_apu.patch` is now
  three commits on `cv32e40p_v1.8.3` in `github.com/mzahorodniuk/cv32e40p` (branch
  `simplyv-coproc`, tag `simplyv-v1.8.3-coproc1`): COPROC ports, the jalr stall, the
  custom-0 decode. Each commit lints clean with Verilator at `COPROC=1`.
  - `fetch_sources.sh` clones the tag; the patch step is gone. It now removes a stale
    clone first (a failed `git clone` used to fall back to it silently) and stops if
    `cv32e40p_top.sv` has no `COPROC`. `coproc_soc` copies the clone without patching.
  - **Checks:** the fetched `rtl/` is byte-identical to the old patched one, with the
    same `rtl.flist`; `coproc_soc all-cores` PASS (16 runs: 3 cores, APU and AXI, RMs
    q f, stall 0 and 30). No bitstream rebuilt: the RTL is unchanged.

- 2026-10-20 — **Step 20, second round: the sensor emulator and RM H removed.**
  - **Emulator:** `rtl/sens/` (`sens_emu.sv`, `sens_emu_regs.sv`), its MBUS range
    `SENSEMU_0` (MBUS 5 masters × 7 slaves, config regenerated, crossbar rebuilt), the
    `SENS_EMU` define, `hw/sim/sens_emu`, `sw/host/sens_feed.py`, the emulator part of
    `sens.h`. The Quad SPI now drives the JB pins directly; DRDY (JB7), synchronised, is
    PLIC line 7. `sens.h` gained `sens_write_reg()` for the part's configuration.
  - **Example:** `ae_stream_cpu` (host-fed rides through the emulator) became
    `ae_sensor`: WHO_AM_I, then on every DRDY read the sample and store it into the ring,
    every `HOP` samples score the window, one line per second, `DURATION_S` seconds.
    Not run: it needs a sensor on Pmod JB.
  - **RM H:** `rm_h/`, `golden_rm_h.h`, its vectors; `rm_q_hls.py` keeps only the
    QONNX path (RM Q by default; the float-model path, hls4ml's post-training
    quantisation, is gone). Defaults now `NN_RMS="q f"`; `coproc_soc all-cores` runs Q
    and F.
  - **Checks:** `coproc_rm` q, f PASS; `coproc_soc all-cores` 16 of 16 PASS; feature
    csim 0 failing; Vivado lint of the default design (5 × 7 MBUS, NN_RM=q) only PicoRV32's waived findings; lib and 15 examples (`ae_sensor` with hop 104
    and 1) build for the CV32E40P and PicoRV32.

- 2026-10-20 — **Step 20: clean-up** (section 3). Removed:
  - **RTL:** `coproc/nn_ae/` (hand-written network `nn_rp.sv` and feature unit
    `nn_feat.sv`), `rm_a`, `rm_b`, `rm_c`, `rm_echo`; `sdma/sdma_top.sv` (sensor DMA);
    the floorplans `nn_rp_pblock.xdc` (Arty) and `nn_rp_pblock_xc7a100t.xdc` (one region):
    no remaining RM fits them (Q 11,063 LUT, F 8,363 against 7,600).
  - **Build switches:** `FEAT` (the HLS feature unit is the only one), `SDMA`, `SDMA_JB`.
    Defaults now `NN_RM=q`, `NN_RMS="q f h"`, `NN_PBLOCK=wide`.
  - **Config:** `SDMA_MASTER` (MBUS 5 masters × 8 slaves); the emulator's range
    `SDMA_0` is now `SENSEMU_0` (same address, 0x70000; class `sensemu.py`); the RTL
    directory `rtl/sdma/` is now `rtl/sens/`; PLIC line 7 is `PLIC_SENS_INTERRUPT`.
  - **Simulation:** `hw/sim/coproc_core` (shim tests on the echo RM; its patched-core
    build moved into `hw/sim/coproc_soc`), `hw/sim/sdma`, vectors of A, B, C.
  - **Software:** `sdma.h`/`sdma.c`, examples `ae_stream` (DMA) and `coproc_echo`,
    `golden_rm_{a,b,c}.h`, RM A's int12 checks in `ae_coproc`/`ae_feat` and in the ride
    reference (`ae_ride_coproc.py` now always uses the QONNX model, check 2);
    `rm_common.py` is a helper library only (its CLI and package writer for the
    hand-written RMs are gone); host campaigns of A/B/C (`stage2_eval.sh`,
    `stage2_feat_eval.sh`, `campaign_coproc.sh`); `sdma_feed.py` is `sens_feed.py`
    (default ELF `ae_stream_cpu`). The CPU baseline (`ae_opt`, `ae_kernel.h`,
    `weights_i12.h`) stays.
  - **Checks:** `coproc_rm` h, q, f PASS (FWIN 328, FFIN 120-168 cycles);
    `coproc_soc all-cores` 24 of 24 PASS (CV32E40P APU and NNCTL, Ibex, PicoRV32 × h, q,
    f, with and without stalls); `hw/sim/sens_emu` PASS; feature csim (g++) 0 failing on
    2,323 windows; Vivado lint of the default design (`NN_RM=q`, 5 MBUS masters, MBUS
    crossbar IP rebuilt) only PicoRV32's waived findings; lib and 15 examples build for
    the CV32E40P and PicoRV32. No new bitstream: the kept builds on disk are of the old
    design.

- 2026-10-20 — **Step 19 done: the core reads the sensor through an AXI Quad SPI**
  (kept in `hw/xilinx/build_nexys_senscpu/`; logs `doc/figures/data/*_nexys_senscpu*`;
  results in `STAGE2_RESULTS.md` Q13). Branch work in a second worktree
  (`step19-senscpu`), cherry-picked onto `nexys`.
  - **19a, RTL and simulation.** Quad SPI on PBUS (`SPI` 0x20800, 1.25 MHz SCLK),
    latched DRDY in `sens_emu` (also clears while stopped, so the DMA's rising-edge
    trigger never stalls on a stale level), `sens_emu_regs` at SDMA_0 with EMU_OVR,
    `SDMA` / `SENS_JB` defines. `hw/sim/sens_emu` PASS (a pulsed DRDY and an OVR that
    counts every sample both fail it); `hw/sim/sdma` PASS in all five cases.
  - **19b, software.** `nn_ring.h` (shared with `sdma.h`), `sens.h`/`sens.c`, example
    `ae_stream_cpu`.
  - **19c, build** (`DFX=1 NN_RMS="a b c h" NN_PBLOCK=wide`, `FEAT=hls`, no `SDMA`): all
    five runs WNS +6.303 ns, WHS ≥ +0.018 ns, 0 failing endpoints; `pr_verify` passes.
    Whole design 23,293 LUT (24,315 with the DMA): `sdma_top` 1,500 LUT / 1,205 FF out;
    Quad SPI 364 / 551 and emulator slave 406 / 406 + 1 RAMB36 in; the MBUS crossbar
    289 LUT smaller with the idle `SDMA_MASTER`.
  - **The first build stopped at elaboration**: `CONCAT_AXILITE_SLAVES_ARRAY6` (new, for
    the 6-slave PBUS) undefined. Every packaged custom IP carries its own copy of
    `simplyv_axi.svh` from when it was built (19 copies, none with the macro), the
    include resolved to one of them, and the include guard hid the real header.
    `add_xilinx_sources.tcl` now sets `rtl/headers` as the include directory.
  - **Board, over Ethernet** (the full bitstream over USB once; a `socreset` before the
    first load): `hello_world` exit 0; `ae_feat` / `ae_feat_axi` PASS with A; WHO_AM_I
    0x6C through the Quad SPI. `ae_stream_cpu`, all 20 rides played at 416 Hz through the
    emulator: **hop 104** 2,166 / 2,166 windows, **hop 1** 224,375 / 224,375, 20 of 20
    rides bit-exact in both, OVR 0, no sample lost, no error answer.
  - **CPU cost.** Handler 2,932 cycles per sample, 4,141 / 4,203 per window (hop 104 /
    hop 1, of which 1,023 / 1,035 the co-processor's ops); core load **6.1 % / 8.7 %**
    against the DMA's 0.03 % / 3.4 % at 416 Hz (3.1 % / 4.4 % and 0.02 % / 1.7 % at the
    real 208 Hz). Each Quad SPI register access costs about 120 core
    cycles through PBUS's clock and protocol converters, so the sample read is bound by
    its ~16 accesses, not by the 45 µs on the wire. The first version (inhibit around
    each transfer, SR polled per byte) took 3,628 cycles per sample; checked on the board
    with `peek`/`poke` that a DTR write starts the transfer uninhibited and that RXOCC is
    count − 1, then cut to 2,932.
  - `sdma_feed.py` waited only 300 polls for `_exit_code`; `ae_stream_cpu`'s longer report
    at 9600 baud outlasted it. It now waits up to 15 s.
  - **`SDMA=1`** (`SDMA=1 NN_RM=a`, static, kept in `hw/xilinx/build_nexys_sdma1/`):
    WNS +5.608 ns, WHS +0.026 ns, 0 failing endpoints; the idle Quad SPI stays (362 LUT).
    `ae_feat` PASS with A (986 cycles); `ae_stream` (on the refactored `sdma.h`), all 20
    rides at hop 104: 20 of 20 bit-exact, MISSED 0, handler 1,522 cycles per window
    (1,011 the ops; Q11: 1,646 / 1,125 with the RTL feature unit). Q11 stays reproducible.
  - The board is left with `build_nexys_senscpu` (the default build, RM A).

- 2026-10-20 — **Step 15 stage 2 done: the feature unit from Vitis HLS** (kept in
  `hw/xilinx/build_nexys_feathls/`; logs `doc/figures/data/*_nexys_feathls*`; results
  in `STAGE2_RESULTS.md` Q10).
  - **Kernel** `hw/xilinx/hls/feat/feat_top.cpp` (Vitis HLS 2024.2): C simulation
    bit-exact on all 2,323 windows of `fvectors_a.txt` as one WIN and as two; WIN loop
    II = 1; FIN about 160 cycles.
  - **Area, out of context** (`ooc_area.tcl feat` / `feat_rtl`): 2,153 LUT, 1,829 FF,
    13 DSP against `nn_feat.sv`'s 1,169 / 654 / 8 (the plan quoted 2,314 LUT for
    `nn_feat`; the same flow gives 1,169). The first version had 2,439 LUT / 3,149 FF:
    the CLR → WIN → FIN chain in one call gave every static two copies, and the 336-bit
    `ap_vld` output cost a local array, the port register and the wrapper's latch. One op
    per call (a CLR done on the WIN's first word) and the `{index, value}` stream fixed
    both, and the write-back now overlaps FIN.
  - **Simulation:** `coproc_rm FEAT=hls` PASS for a b c h q f; FWIN 208 328 cycles (325),
    FFIN 0 to WAIT 120-168 (226-274); the skid FIFO never held more than 1 word.
    `coproc_soc FEAT=hls` PASS on the CV32E40P, APU (A) and NNCTL (Q).
  - **Build** (`FEAT=hls DFX=1 NN_RMS="a b c h" NN_PBLOCK=wide`): all five runs WNS
    +5.945 ns, WHS +0.026 ns, 0 failing endpoints; `pr_verify` passes. RP with A 4,832
    LUT / 4,032 FF / 25 DSP (RTL unit: 3,947 / 2,857 / 20); that is 64 % of the default
    one-region Pblock's 7,600 LUT (25 of its 40 DSP), placed here in 2,096 slices of the
    wide Pblock against the default one's 1,900, so the fit is by count, not proven by a
    build.
  - **Board, over Ethernet:** `ae_feat` and `ae_feat_axi` PASS bit-exact with A, B, C, H.
    FFIN job 162 cycles (268); window APU / AXI A 986 / 1,040 (1,089 / 1,143), C 1,022 /
    1,076, H 728 / 782. Swap test H → C → B → grey → A twice, 25 s apart, ICAP over
    Ethernet, `coproc_loop_feat`: **bad = 0** over 1,757,811 windows; 5 error answers, each
    in the second of a recouple (as in 18g). The first load after programming hit an MBUS
    error; one `socreset` fixed it (as with Ibex in 18h).
  - The `board_w5500.py run` of the loop held the controller's command port, so the first
    swap sequence was refused; the loop now goes `load` + `uart` (port 5001).
  - `FEAT` defaults to `hls` since; `FEAT=rtl` keeps `nn_feat.sv`.

- 2026-10-19 — **Step 18 performance campaign** (`doc/figures/data/perf_qonnx/`,
  `STAGE2_RESULTS.md` Q12). A fair CPU baseline first: `sw/host/cpu_baseline_header.py` writes the
  QONNX network as C (`ae_common/qonnx_w8a8.h`; its arithmetic checked against
  `lib/qonnx_int.py` on 6,262 vectors) and example `ae_qonnx` runs it with
  `extract_features()` on the core alone, bit-exact against RM Q's table (CV32E40P: 57,803
  inference / 161,225 window cycles). `sw/host/campaign_speedup.sh` programs a core's build
  and runs `ae_qonnx`, then per RM `ae_coproc[_axi]`, `ae_feat[_axi]`, `coproc_bench[_axi]`,
  N = 10 each, over Ethernet (XSDB for MicroBlaze-V); `campaign_speedup_report.py` makes the table and
  `doc/figures/perf_qonnx_speedup.png`. 460 of 460 runs PASS. Window speed-up F / Q:
  CV32E40P 184x / 194x (APU), Ibex 180x / 190x, PicoRV32 268x / 281x, MicroBlaze-V 221x /
  232x; every core keeps hop 1 at 208 Hz (CPU alone: hop 2-4).
  - The first MicroBlaze-V pass failed every co-processor run (RP decoupled): `socreset`
    leaves the core held, which `board_w5500.py run` releases but XSDB does not. The
    campaign now releases it for MicroBlaze-V; re-run, all PASS.

- 2026-10-19 — **Step 18h done: RMs F and Q with Ibex, PicoRV32 and MicroBlaze-V on
  the board** (kept in `hw/xilinx/build_nexys_qonnx_{ibex,pico,mbv}/`; logs
  `doc/figures/data/*_nexys_qonnx_{ibex,pico,mbv}*`). Each build:
  `CORE_SELECTOR=<core>` in the environment (it overrides `hw/xilinx/make/config.mk`,
  so no tracked config changes), `DFX=1 NN_RMS="f q" NN_PBLOCK=wide`.

  | core (NNCTL) | WNS / WHS ns | whole design LUT (F) | window F / Q | CPU alone | swap test, bad = 0 over |
  |---|---|---|---|---|---|
  | Ibex | +6.228 / +0.012 | 25,183 | 939 / 890 | 176,045 | 1,735,048 |
  | PicoRV32 | +7.050 / +0.026 | 21,949 | 1,084 / 1,035 | 300,341 | 1,092,518 |
  | MicroBlaze-V | +6.157 / +0.029 | 22,844 | 994 / 945 | 228,508 | 1,417,067 |

  `pr_verify` passes for every build; `hello_world`, `ae_feat_axi` and
  `ae_coproc_axi` PASS bit-exact with F and Q on every core; swap tests F ↔ Q ↔
  greybox through the ICAP over Ethernet, 30 s apart, `coproc_loop_feat_axi`.
  - **Ibex: hold.** The first build failed hold by 0.100 ns (MBUS register slice →
    load-store unit, 1.676 ns of clock skew from Ibex's latch-based core clock gate).
    `fetch_sources.sh` now swaps in a pass-through, as step 0 did for the CV32E40P.
    The `custom_ibex` IP only rebuilds when `hw/xilinx/ips/custom_ibex.xci` is removed
    (it depends on the wrapper and `config.tcl`, not on the RTL).
  - **Ibex: first hold after programming** wedged MBUS (every management access an
    error); one `board_w5500.py socreset` recovered it, and every later run worked. Not
    traced; PicoRV32 got a `socreset` before its first run as a precaution.
  - **PicoRV32**: `VIO_RESETN_DEFAULT` stays 1 (the config parser asks for 0 only when
    the CSV names PicoRV32; the management controller holds the core during every
    load). Software with `CORE=picorv32`, libraries rebuilt.
  - **MicroBlaze-V**: loaded with `xsdb scripts/load_binary/xsdb_run_elf.tcl <elf>`
    (hw_server started by hand), UART over Ethernet; the default RV32IMC software runs
    unchanged (`mcountinhibit` included).
  - **Host RM_ID after a swap** read as ARG while an NNCTL loop ran: the host's
    INFO and the core's ops share NNCTL's argument registers (op-by-op sharing, Q7).
    The loop always reported the right RM.
  - The board is left with `build_nexys_qonnx` (CV32E40P, RM A).

- 2026-10-19 — **Step 18g done: RMs F and Q on the board with the CV32E40P** (kept in
  `hw/xilinx/build_nexys_qonnx/`; logs `doc/figures/data/*_nexys_qonnx*`).
  - **Build** (`DFX=1 NN_RMS="a h q f" NN_PBLOCK=wide`, about 2 h): all five runs WNS
    +6.555 ns, WHS +0.021 ns, 0 failing endpoints; `pr_verify` passes (F, Q, H, greybox
    against impl_1). RP in the wide Pblock (LUT / FF / DSP / BRAM tiles / slices):
    A 3,947 / 2,857 / 20 / 0 / 33 %; **F 8,363 / 11,753 / 72 / 28.5 / 77 %**;
    **Q 11,063 / 8,800 / 40 / 6.5 / 81 %**; H 12,718 / 9,857 / 65 / 12.5 / 83 %. Whole
    design 23,429 LUT with A, 27,845 with F. Partials 2,756,915 B.
  - **Examples over Ethernet** (each RM swapped in through the ICAP): `hello_world`
    exit 0; `ae_feat`, `ae_feat_axi`, `ae_coproc`, `ae_coproc_axi` PASS bit-exact with
    A, F, Q and H. Window (FWIN + FFIN 1, APU / AXI): **F 878 / 932, Q 829 / 883**,
    H 831 / 885, A 1,089 / 1,143 cycles; inference alone (RUN to WAIT) F 344 (RM busy
    180), Q 295 (131), A 555 (391).
  - **Swap tests**, A → F → Q → H → greybox → A, 30 s apart, every result checked
    against the table of the RM that answered:
    - ICAP over Ethernet, `coproc_loop_feat` (APU): **bad = 0** over 1,923,100
      windows; 1,836 ms per partial. Two error answers, each in the second of a
      recouple, most likely a window cut by the decouple whose FFIN then finds an
      incomplete count (not traced); never a wrong result.
    - JTAG at 30 MHz, `coproc_loop_feat_axi` (NNCTL): **bad = 0** over 1,731,859
      windows; load 935-971 ms, decoupled 1,307-1,411 ms.
    - Loop rate (windows/s, APU / AXI): F 7,432 / 6,632, Q 7,672 / 6,816, H 7,768 /
      6,888, A 7,792 / 6,976.
  - **Sensor DMA, all 20 rides at hop 104, played at 416 Hz** (`ae_stream`, `sdma_feed.py`):
    F and Q **PASS bit-exact**, 20 of 20 report lines equal to the QONNX reference,
    MISSED 0, no error answer; interrupt handler 1,408 (F) / 1,359 (Q) cycles per
    window, of which 907 / 858 the co-processor's ops (A in step 17c: 1,646 / 1,125).
    `ae_ride_coproc.py export --qonnx` writes the QONNX model's sums, and
    `check = 2` (`nn_rm_reference()`, `nn_rm_table.h`) tells the device they belong to
    RMs F and Q (1: RM A's int12 network), so `ae_stream` and `ae_ride_coproc` check them.
  - **Lint.** The next build (Ibex, F first) stopped at the lint gate on two
    mixed-signedness index expressions in `nn_finn/nn_top.sv` (A was first here, so its
    lint did not see F). The loop indices are unsigned now; same logic, so this build
    stands.

- 2026-10-19 — **Steps 18b-18f done: RMs Q and F, the software, the multi-core bench.**
  - **18b, RM Q** (`rm_q_hls.py --rm q --qonnx`, hls4ml 1.3.0's ONNX front-end;
    qonnx 1.0.0, onnx and onnxruntime added to `~/.venvs/hls4ml` after a dry run showed no
    installed package would change). Two settings: the graph input pinned to
    `fixed<16,2>` (the default `fixed<16,6>` dropped four fraction bits: 235 of 2,166
    windows differed), and accumulators sized from a no-overflow bound (26/19/15/19 bits
    instead of 33). C model == `lib/qonnx_int.py` on 2,166 + 4,096 + 157 vectors; Vitis
    HLS 2024.2 latency 126-130 cycles; out of context 9,397 LUT, 7,265 FF, 32 DSP,
    6.5 BRAM tiles (H: 10,580 LUT, 57 DSP). `coproc_rm NN_RM=q` PASS, RUN to WAIT 138.
  - **18c, FINN** (v0.10.1 in Docker, `~/finn`, image built with `SKIP_XRT`;
    `hw/xilinx/finn/`). Decisions forced by the tools:
    - Vivado/Vitis HLS **2024.2**, not FINN's 2022.2: the 2022.2 install has no 7-series
      parts. The entrypoint insists on XRT when it finds Vitis, so `VITIS_PATH` is hidden.
    - The 16-bit input and output Quant nodes are removed (the output one would be a
      MultiThreshold with 65,535 steps per channel); the partition ends at the last
      MVAU's accumulator, and `Mul(2^-13)` + the bias go to the RTL adapter.
    - FINN computes thresholds for round-half-up whatever `rounding_mode` says: every
      threshold is moved up half a step for FLOOR (exact with power-of-two steps).
    - v0.10.1's `RoundAndClipThresholds` types only thresholds it changes; ours are
      integers already, so they get the input's integer type explicitly.
    - Standalone RTL thresholding (binary search over thresholds in memory) instead of
      255 comparators per PE in the MVAUs; MVAUs forced to HLS (`MVAU_rtl` instantiates
      DSP48 primitives: no Verilator, not plain RTL).
    - Folding SIMD/PE 7/4, 8/1, 2/4, 8/3; FIFOs depth 2.
    FINN's rtlsim of the stitched design == `lib/qonnx_int.py` on all 6,262 golden vectors.
  - **18d, RM F** (`rm_f_finn.py`): FINN's single source file with each module
    once, the HLS ROMs and RTL thresholds inlined (no `$readmemh`, no build paths),
    SystemVerilog (`rm_f/finn/finn_design.sv`). `nn_finn/nn_top.sv` streams the
    features into it and does bias, shift, saturation and score with the HLS core's
    ports, so F reuses `nn_hls/nn_rp.sv`. `coproc_rm NN_RM=f` PASS (RUN to WAIT 187);
    a, b, c, h, q still PASS; F's golden results equal Q's. Out of context 6,141 LUT,
    10,211 FF, 64 DSP, 28.5 BRAM tiles. One source rule for both benches,
    `hw/sim/rm_files.mk`, and in both Vivado scripts.
  - **18e, software.** `nn_rm_table.h` knows F and Q; `CORE=picorv32` builds without C and
    with `NO_ZICSR` (startup skips its CSR writes, `rdcycle` for the counter); example
    `coproc_loop_feat_axi`.
  - **18f, `hw/sim/coproc_soc`**: CV32E40P (APU and NNCTL), Ibex and PicoRV32 run
    firmware against NNCTL, NNMEM and a network RM. `make all-cores`: 32 of 32 PASS
    (RMs a, h, q, f; no stalls and 30 % grant stalls). PicoRV32's wrapper ignores the
    grant and holds the request until the response, and Vivado's Ibex file list is
    unordered: both handled in the bench. `coproc_core` and `sdma` still PASS.

- 2026-10-19 — **Step 18a done: one Brevitas model, exported to QONNX.**
  `~/maintenance_prediction` commit `13e281f` (`lib/qmodel.py`, `lib/qonnx_int.py`,
  `scripts/fpga_qonnx.py`; only these files, the owner's uncommitted retrain stays
  as it is). Float model: the current `models/daeparam_fhi.pt` (2026-10-16), copied to
  `sw/host/models/daeparam_fhi_2026-10-16.pt`.
  - Layers: weight scales 2^-7, 2^-7, 2^-6, 2^-7; activation exponents -14 (in), -7
    (uint8), -5 (latent int8), -6 (uint8), -14 (out). Largest |weight code| 90.
  - Integer reference == QONNX float64 on 2,166 dataset and 4,096 random vectors; the
    Brevitas model (float32) gives the same score on every window.
  - Per-ride separation (Q2.14 units): float 13,090.3 / 15,974.5 (+2,884.2); PTQ
    +2,780.0 (4.60 %); QAT +2,792.4, score error 3.18 %. Two runs, identical files.
  - Decisions: FLOOR rather than ROUND (FINN's thresholds round ties up, QONNX's ROUND
    to even); per-tensor weights (hls4ml turns per-channel scales into extra
    layers); the input Quant is Q2.14 itself, so the features go in unchanged.

- 2026-10-15 — **Step 17c done: rides streamed through the sensor DMA, scored on its
  interrupt** (build `build_nexys_sdma`; logs `doc/figures/data/ae_stream_nexys_sdma_hop*`;
  results in `STAGE2_RESULTS.md` Q11).
  - **Software.** `sdma.h`/`sdma.c` in `lib/simplyv` (setup, pass-through, emulator push,
    window pieces; `sdma_window()` when `nn_coproc.h` comes first); example `ae_stream`
    (scores in the PLIC handler, reports per ride as `ae_ride_coproc`, checks each
    ride's sum and weighted sum); host `sw/host/sdma_feed.py` (loads the ELF, describes
    each ride in `stream_ctl`, keeps the emulator FIFO at 256-512 samples through the
    push window, then runs `ae_ride_coproc.py compare`).
  - **Reference model.** `~/maintenance_prediction/models/daeparam_fhi.pt` was retrained
    on 2026-10-14 and is no longer RM A's network (the old hop-1 export has `check = 0`).
    The committed version there (`dee4da3`) is: it equals `weights_i12.h` and reproduces
    the golden windows. Kept as `sw/host/models/daeparam_fhi_rm_a.pt`; exports use
    `--model` with it.
  - **Board, all 20 rides played at 416 Hz, Ethernet only:** hop 104, 2,166 windows; hop 1
    (mirror), 224,375 windows. Every ride bit-exact against the integer reference, and
    every report line equal to the export's. MISSED 0, no DMA error, no error answer,
    FIFO never below 173.
  - **CPU per window:** 1,646 (hop 104) / 1,658 (hop 1) cycles in the interrupt handler,
    1,125 / 1,138 of them the co-processor's ops, against 5,172 + 1,086 = 6,258 with the
    CPU copy (3.8x less). At hop 1 that is 3.4 % of the core.

- 2026-10-15 — **Step 17b done: sensor DMA in the Nexys SoC** (kept in
  `hw/xilinx/build_nexys_sdma/`; logs `doc/figures/data/*_nexys_sdma*`).
  - **Config.** MBUS master `SDMA_MASTER` and range `SDMA_0` (0x70000, 4 KiB):
    6 masters × 8 slaves; `sdma.py` peripheral class; regenerated crossbar, interconnect,
    `simplyv_conf.h`, `memory_map.csv`. `sdma_top` in every embedded build; JB pins with
    `SDMA_JB` (on for the Nexys, `SDMA_JB=0` leaves them out), the emulator with
    `SENS_EMU` (on unless `SENS_EMU=0`). IRQ on PLIC line 7.
  - **Pins.** JB1 CS_n D14, JB2 MOSI F16, JB3 MISO G16, JB4 SCLK H14, JB7 DRDY E16;
    MISO and DRDY pulled down; false paths as on JA. The SPI registers are not in the
    IOBs (the pin/emulator mux sits behind them); at 2.5 MHz with a run-time sample
    point that does not matter.
  - **Build** (`DFX=1 NN_RMS="a b c h" NN_PBLOCK=wide`): all five runs WNS +6.555 ns,
    WHS +0.021 ns, 0 failing endpoints; `pr_verify` passes (B, C, grey, H against 1).
    Lint: only unused address bits and strobes in `sdma_top`.
  - **Area** (impl_1, A): whole design 23,429 LUT, 19,093 FF, 35 RAMB36 (+2,243 LUT,
    +1,434 FF, +1 RAMB36 over `build_nexys_mgmt`): `sdma_top` 1,498 LUT, 1,205 FF,
    1 RAMB36 (`mgmt_spi` 263, `mgmt_axi` 41, `sens_emu` 199 LUT); the 6×8 crossbar
    +738 LUT.
  - **Board, over Ethernet:** `hello_world` exit 0; `ae_feat` with A PASS, window
    1,084 cycles (unchanged); SDMA_0 reads its reset values (STATUS 0x53440100).

- 2026-10-15 — **Step 17a done: sensor DMA RTL in simulation** (`hw/sim/sdma`, `make`).
  `sdma_top` (`mgmt_spi` and `mgmt_axi` unchanged inside) + `sens_emu`, against an AXI
  memory with random delays standing in for NNMEM. Five cases: hop 104 (L 2,048), hop 2
  with wrap (L 512), hop 1 with the mirror and wrap (L 512), hop 104 with the mirror,
  hop 208 with wrap (L 400).
  - NNMEM image (32 KiB, both rings) byte-exact against `sdma_ref.py` in every case;
    every served window read back the way the CPU will (even ring or mirror, split
    at the wrap: up to 206 split and 394 mirror windows per case) equals the samples;
    window log, SAMPLE_CNT, WIN_CNT and MISSED (3 windows left pending → 3) as expected.
  - WHO_AM_I `0x6C` through the pass-through at MISO sample points 0-7 (div 3), so
    the default samp is 4; a stale RX byte left by the pass-through is dropped.
  - PERIOD timer: 10 samples in 30,500 cycles at 3,000. An MBUS error (ring outside
    the memory) sets STATUS.err, stops the DMA (no further writes), EN clears it.
  - One sample takes the DMA 507 cycles (530 with the mirror; max 571), 0.5 % of the
    208 Hz period; nearly all of it is the 7 SPI bytes at 2.5 MHz.
  - Two RTL mutations (one wrong byte strobe; MISSED counted wrongly) both fail.

- 2026-10-15 — **Step 17 planned: sensor DMA** (section 3). Sub-steps 17a-17c now;
  17d waits for the owner's STM32 wiring, 17e for a sensor choice.

- 2026-10-15 — **Step 16 done: the board managed over Ethernet** (kept in
  `hw/xilinx/build_nexys_mgmt/`; logs `doc/figures/data/net_*_nexys_mgmt*`). Everything
  below with no OpenOCD and no hw_server running, the full bitstream loaded once over USB.
  - **Examples:** `board_w5500.py run hello_world` (3,328 B loaded and verified in 7 ms,
    exit 0); `ae_feat` PASS with A (1,084 cycles per window) and with H (826).
  - **DFX through the ICAP:** 2,756,796 B partial in 1,836 ms (1.50 MB/s, the SPI at
    12.5 MHz; JTAG at 30 MHz: 844 ms), STAT 0x56107dfc (no CRC error), RM_ID read back
    through NNCTL after every swap. Swap test A → H → C → greybox → A, 30 s apart,
    `coproc_loop_feat` on the UART over TCP: **bad = 0** over 909,179 windows, err = 0;
    decoupled 1,842-1,844 ms per swap.
  - **Recovery without USB:** `socreset` (everything but the controller), then `run`
    works at once; TCP into the controller 1.49 MB/s.
  - **Fixed on the way:**
    - The W5500 reads `Sn_TX_WR` back as it was at the last SEND, so a reply's header
      was overwritten by its data; the firmware keeps the pointer itself, and the
      simulation model now behaves like the chip (it reproduces the failure).
    - Holding the core in reset while it ran wedged BRAM_0: its AXI bridges run on the
      system reset and were left with a half-done transaction. `rv_socket` now
      quiesces the core first (no new request, outstanding ones counted out), and
      only then is it reset (STATUS bit 3). The VIO core reset still has the old
      behaviour.
    - New firmware goes into a kept build with `hw/xilinx/mgmt/fw_update.sh` (updatemem
      with the MMI the build writes; checked: the same firmware gives the same
      bitstream but for the header date).
  - **Build:** all five runs WNS +6.893 ns, WHS +0.024 ns, 0 failing endpoints;
    `pr_verify` passes.

- 2026-10-15 — **Step 16, management controller built into the SoC** (kept in
  `hw/xilinx/build_nexys_mgmt/`; Ethernet tests pending: the host's `enp2s0` has no
  address yet).
  - **Bring-up** (`hw/xilinx/mgmt/`, 2-minute builds): the W5500 answered only after a
    pin probe found the wiring (JA1 SCLK, JA2 CS, JA3 MOSI, JA4 MISO; the stated list
    was mirrored). SPI passes at 6.25 / 8.3 / 12.5 MHz with 7 / 5 / 3 sample points,
    not at 25 MHz; the firmware sweeps at every start and takes 12.5 MHz. ICAP readback
    works (IDCODE 0x13631093), the word is on the output for cycles 2-4 only.
  - **Build** (`DFX=1 NN_RMS="a b c h" NN_PBLOCK=wide`, `MGMT_ETH` on by default for the
    Nexys): all five runs WNS +5.931 ns (the 50 MHz controller), WHS +0.016 ns or better,
    0 failing endpoints; `pr_verify` passes. Controller 2,145 LUT, 1,549 FF, 8 BRAM36;
    whole design 21,168 LUT with A (+3,257 with the MBUS port and clock converter).
  - **Board, USB path unchanged:** `hello_world` prints and stops at `_exit_wfi_ok`;
    `ae_feat` with A PASS, window 1,084 cycles.
  - **Build fixes:** the lint gate waives findings in third-party `picorv32.v` only;
    the firmware image is a `.mem` file (Vivado did not find a `.hex` by name) and a
    `$readmem` file synthesis cannot open (Synth 8-4445) now stops the build.

- 2026-10-15 — **The merged line on the Nexys** (branch `nexys` = step 15 + `main`;
  kept in `hw/xilinx/build_nexys_merged/`; logs `doc/figures/data/*_nexys_merged*`).
  - **Build** (`DFX=1 NN_RMS="a b c h" NN_PBLOCK=wide`, 41 min with the IPs already
    built): all five runs WNS +15.048 ns, WHS +0.031 ns or better, 0 failing endpoints;
    `pr_verify` passes (B, C, H, greybox). Whole design 17,911 LUT with A (step 15:
    18,729), 26,686 with H (27,498): the smaller feature unit from `main`. RP with A
    3,943 LUT, 20 DSP. Partials 2,756,915 B.
  - **Board** (Nexys): control 63,813 inference cycles; `ae_feat` / `ae_feat_axi` PASS
    with A (window 1,084 / 1,143 cycles) and H (826 / 885; step 15: 823 / 882, FFIN +3);
    swap test A → H → C → greybox → A, 30 s apart, 30 MHz TCK, `coproc_loop_feat`:
    **bad = 0** over 930,793 windows, err = 0; load 844 ms, decoupled 1,109-1,114 ms.
  - **`board_jtag.sh`** now stops only this board's OpenOCD and hw_server (by the
    `XILINX_JTAG_SERIAL` in their environment), so a session on the Arty is left alone.

- 2026-10-11 — **Step 15, stage 1 done on the Nexys: RM H, the network from hls4ml**
  (branch `step15-hls4ml`; kept in `hw/xilinx/build_nexys_hls/`; results in
  `STAGE2_RESULTS.md` Q10).
  - **Build** (`DFX=1 NN_RMS="a b c h" NN_PBLOCK=wide`): all five runs WNS +14.285 ns,
    WHS +0.024 ns, 0 failing endpoints; `pr_verify` passes (B, C, H, greybox against
    impl_1). The Pblock snapped to 5,200 slices (20,800 LUT, 120 DSP). RP with H 13,529
    LUT (65 %), 4,493 slices (86 %), 10,435 FF, 65 DSP, 12.5 BRAM; with A 4,760 LUT,
    20 DSP. Whole design 27,498 LUT with H, 18,729 with A. Partials 2,756,915 B (one
    region: 1,071,171 B).
  - **Board** (Nexys):
    - `ae_feat` / `ae_feat_axi` with H (full bitstream impl_h): PASS, the 8 golden
      windows exact against H's table, features exact against the CPU; window 823 cycles
      over the APU (A in step 11: 1,086), 882 over AXI (1,141); FFIN 1 job 410 cycles;
    - swap test A → H → C → greybox → A, 30 s apart, 30 MHz TCK, `coproc_loop_feat`:
      **bad = 0** over 1,970,574 windows; A 7,376, H 8,048, C 7,232 windows/s; load
      896-930 ms, decoupled 1,275-1,306 ms per swap.
  - **Stale binaries.** The examples' Makefiles do not track headers: after the new RM
    table, `make` rebuilt nothing and the first run reported "unknown RM". `make clean`
    first whenever `ae_common/*.h` changes.
  - **Accuracy** (2,166 dataset windows, per-ride mean score, healthy max / faulty
    min): float 11,084.1 / 14,656.0; int12 RM A 11,082.1 / 14,658.1; hls4ml RM H
    11,082.9 / 14,656.9, separation holds. H's score differs from A's by 0.175 % on
    average (max 124 units). Per-tensor 12-bit weights instead: 1.2 %.
  - **Area of the HLS core** (`hw/xilinx/hls/ooc_area.tcl`, Vivado out of context;
    the HLS estimates were more than twice these):

    ```
    hls4ml default (DATAFLOW), reuse 84,32,32,32   15,485 LUT 15,508 FF  34 DSP
    no DATAFLOW,               reuse 84,32,32,32   11,861 LUT  9,639 FF  34 DSP
    + bounded accumulators,    reuse 84,32,32,32   11,736 LUT  8,658 FF  33 DSP
                               reuse 672,64,64,672 12,406 LUT 11,158 FF   4 DSP (unbounded acc)
                               reuse 84,32,2,32    11,167 LUT  8,830 FF  63 DSP
                               reuse 21,32,32,32   10,580 LUT  8,322 FF  57 DSP  <- RM H
                               reuse 21,32,2,32     9,990 LUT  8,494 FF  87 DSP
    ```

    About 10k LUT is hls4ml's floor for this network in io_parallel: a layer whose
    reuse factor exceeds its inputs (`rf_gt_nin`) muxes every product into all its
    accumulators (~3,400 LUT per layer); otherwise every product needs a DSP. For
    comparison, RM A's whole RP before step 11 (no feature unit) was 2,417 LUT and
    12 DSP (step 14).
  - **Simulation** (`make -C hw/sim/coproc_rm NN_RM=h`): 2,166 dataset + 4,096 random
    vectors and 2,323 feature windows exact against the HLS C model; RUN to WAIT 140
    cycles, STAT 133 (RM A 398 / 391). RMs A, B, C still pass.
  - **Hand-written RTL.** `nn_hls/nn_rp.sv` 430 lines instead of `nn_ae/nn_rp.sv` 667;
    `nn_feat.sv` (474) unchanged until stage 2. Hand-written HLS C++: `nn_top.cpp` 48 lines.
  - **Floorplan.** The RP with H needs about 14,200 LUT and 65 DSP; the one-region
    Pblock has 7,600 / 40. Wide Pblock: X1Y0-X1Y2, 5,300 slices, 120 DSP; X1Y2 and
    X1Y0 hold no configuration sites (ICAP/BSCAN/STARTUP in X0Y1, XADC in X0Y2).
  - The step-11 project moved to `hw/xilinx/build_step11_prj/` (its bitstreams and
    reports are in `build_nexys_feat/`).

- 2026-10-05 — **Step 11 done on the Arty A7-35T** (kept in `hw/xilinx/build_arty_feat/`;
  results in `STAGE2_RESULTS.md` Q9) **and repeatability campaigns, N = 30**
  (`doc/REPEATABILITY.md`).
  - **Smaller feature unit**, same ops, bit-exact:
    - MAC accumulators in the DSP P registers (synchronous clear), pre-scaled by
      N = 208 (x · 208y), so T and N·C need no adders;
    - peak = max(max, −min);
    - 26-bit square-root remainder, operand read through a mux;
    - one subtractor for V and num;
    - the |corr| ≥ 1 test as divider step 0;
    - one output negation; no reset on datapath registers.
  - **Size and verification.** `nn_feat` alone: 1,969 → 1,169 LUT. RM A out of context:
    4,975 → 4,161 LUT. Unit testbench bit-exact for A, B, C. FFIN 226-274 cycles (+3).
  - **Fit.** Out-of-context placement in the 1,000-slice Pblock was still 16 slices short,
    so the Pblock was widened to X36-X61, 1,300 slices. Build (`DFX=1`, RMs a b c):
    - all four runs WNS +14.764 ns, WHS +0.012 ns; `pr_verify` passes;
    - RP with RM A 3,941 LUT (76 %), 2,857 FF, 20 DSP (100 %); feature unit 2,314 LUT;
    - whole design 17,908 LUT (86 %); partial 709,187 B (was 495,067).
  - **Board** (Arty), 30 runs each:
    - `ae_feat` and `ae_feat_axi` PASS for A, B and C;
    - features 657 cycles (APU) / 721 (AXI);
    - window 1,089 cycles (A, B) / 1,125 (C) against 167,234 on the CPU.
  - **Swap test** (Arty): 32 swaps C → B → grey → A with `coproc_loop_feat`:
    - bad = 0 over 1,759,439 windows;
    - load 259 ± 10 ms, decoupled 639 ± 28 ms;
    - 9 `err` answers, all in seconds that contained a swap.
    A first attempt never started the monitor (OpenOCD not up after the preceding swap);
    `campaign_coproc.sh` now checks this and retries.
  - **Repeatability campaigns** (`sw/host/campaign_dram.sh`, `campaign_coproc.sh`,
    `campaign_stats.py`; logs in `doc/figures/data/campaign/`). Every program 30 times:
    - the Stage 1 DRAM system on the Arty, including 30 bitstream loads + MIG
      calibration + JTAG DDR3 tests, recorded in `~/simplyv_ddr` (STAGE1_RESULTS §11);
    - the co-processor system on the Arty (`build_arty_feat`) and on the Nexys
      (`build_nexys_feat`).
    All runs passed, and cycle counts were identical in every run (DRAM refresh moves
    a few cycles).
  - **Host.** The first build attempt ran 6 IP syntheses at once and the host ran out of
    memory, which also stopped the DRAM campaign. Builds now use
    `MAX_VIVADO_INSTANCES=1 IP_SYNTH_JOBS=1`.

- 2026-10-03 — **Step 11 done on the Nexys A7-100T: feature extraction in the RM**
  (worktree `~/riscv_co-processor_nexys`, branch `step11`; kept in
  `hw/xilinx/build_nexys_feat/`; results in `STAGE2_RESULTS.md` Q9).
  - **RTL.** `nn_ae/nn_feat.sv` in every network RM; FCLR / FWIN / FFIN (0x10-0x12),
    RDO 64+i, CAPS bit 1. The static design is unchanged.
  - **Simulation.** RMs A, B, C: 2,166 dataset + 157 edge windows, features bit-exact,
    775 chained scores; old vectors still pass. Corrupted vectors and two RTL mutations
    are caught. FWIN 325 cycles, FFIN 226-271, whole window 955-1,013 (A).
  - **Build** (`DFX=1`, RMs a b c): all four runs WNS +14.446 ns, WHS +0.019 ns, 0
    failing endpoints; `pr_verify` passes. RP with RM A 4,758 LUT (63 % of the Pblock),
    3,435 FF, 20 DSP; the feature unit 3,126 LUT, 1,224 FF, 8 DSP (its 48-bit
    accumulators landed in fabric). Partial 1,071,171 B.
  - **Board** (Nexys):
    - control 167,232;
    - `ae_feat` / `ae_feat_axi` PASS for A, B, C;
    - features 654 cycles (CPU 103,410); window 1,086 (A, B) / 1,122 (C) vs 167,234;
    - swap test A → C → B → grey → A with `coproc_loop_feat`: bad = 0 over 1,084,265
      windows.
  - **UART.** A detached `screen` session held the Nexys UART. `uart_log.py --screen` reads
    the board through that session's log instead of opening the tty a second time.
  - **First board run.** `stage2_feat_eval.sh` stopped (exit 1) after building the loop;
    the cause was not captured, and the same steps by hand passed. The first loop counted
    every window as an error: RDO returns features sign-extended, and the monitor took
    negative features for error codes (fixed: only an upper half of 0x8000 is an error).
  - **Arty: not attempted.** RM A with features (4,758 LUT) exceeds the Arty Pblock's
    4,000. It needs the accumulators in the DSPs (synchronous clear, no asynchronous
    reset) and one shared ALU in the finalisation.
- 2026-09-30 — **Step 10 done: `doc/STAGE2_RESULTS.md`.** Eight questions (correctness,
  performance, access path, portability, flexibility, reconfiguration, robustness, cost),
  each answered by a test on the kept builds. Raw logs in `doc/figures/data/`; figures from
  `sw/host/stage2_plots.py`, area and timing from `sw/host/stage2_collect.py`, detection
  quality from `sw/host/nn_eval_models.py`. Headline: `bad = 0` over 33,565,059 checked
  inferences across 63 partial reconfigurations with the application running (4 builds,
  2 boards, 2 cores).
- 2026-09-30 — **Step 14 done: the Nexys A7-100T** (worktree `~/riscv_co-processor_nexys`,
  IPs are per part; `source settings.sh embedded nexys_a7_100t`; kept in its
  `hw/xilinx/build_nexys_final/`).
  - **Floorplan.** `nn_rp_pblock_xc7a100t.xdc`: all of clock region X1Y1, 1,900 slices,
    40 DSP. A `CLOCKREGION_X1Y1` range snapped to an empty Pblock (HDPR-74), so it is
    given as explicit site ranges (SLICE_X52Y50:X89Y99, DSP48 X1-X2, RAMB X1-X3).
  - **UART.** The upstream constraints put it on Pmod JC (E7/J3). It is now on the on-board
    USB-UART (C4 in, D4 out), as on the Arty.
  - **Build:** 16,385 / 63,400 LUT (26 %); RM A 2,417 LUT in the Pblock (32 %); all four
    runs WNS +16.127 ns, WHS +0.023 ns, 0 failing endpoints; `pr_verify` passes; partial
    1,071,171 B (Arty: 495,067).
  - **Board** (`stage2_eval.sh nexys ... apu`): control 167,232; every RM bit-exact on both
    paths, cycle for cycle as on the Arty; swap test bad = 0 over 2,747,724; TCK sweep
    1,794 / 928 / 656 / 370 ms at 5 / 10 / 15 / 30 MHz (bad = 0 over 8,587,824);
    two masters: 600 NNCTL ops right.
  - The first implementation run was stopped for low memory (two builds next to a Vivado
    GUI). Run one build at a time on this 15 GB machine. The worktree needs its own
    `make -C sw/SoC lib`, since the example Makefiles take the libraries from
    `SIMPLYV_ROOT_DIR`.
- 2026-09-30 — **Step 12 done on Ibex** (Arty, `CORE_SELECTOR=CORE_IBEX`, AXI path
  only, kept in `hw/xilinx/build_arty_ibex/`).
  - **Ibex PERFORMANCE does not fit.** RV32IMCB with 16 PMP regions takes 10,550 LUT for
    the socket (CV32E40P: 6,733); impl_b needs 22,759 LUT of 20,800 (UTLZ-1), and impl_1
    only routes at WNS +0.472 ns / WHS -0.027 ns. `custom_top_wrapper.sv` now selects
    LIGHTWEIGHT (RV32IMC, 4,139 LUT), which runs the same rv32imc binaries.
  - **Build:** 13,763 LUT; all four runs WNS +14.871 ns, WHS +0.025 ns, 0 failing
    endpoints; `pr_verify` passes.
  - **Board** (`sw/host/stage2_eval.sh ibex ... axi`):
    - `ae_opt`: 105,337 + 69,764 = 175,101 cycles/window, bit-exact (Ibex LIGHTWEIGHT
      is slower than the CV32E40P: 167,232).
    - `ae_coproc_axi`: PASS for A, B, C. RM A: inference 940 cycles vs 70,093 for Ibex's
      `infer()` (74.6x); window 106,893 vs 176,046 (1.65x).
    - `coproc_bench_axi`: AXI op 19.1 (write-issued) / 19.5 (read-issue) cycles, within a
      cycle of the CV32E40P's.
    - Swap test A -> C -> B -> grey -> A at 30 MHz with `coproc_loop_axi`: bad = 0 over
      2,099,805; 16 more swaps at 5-30 MHz: bad = 0.
- 2026-09-30 — **Steps 12 and 13 on the Arty with the CV32E40P** (kept in
  `hw/xilinx/build_arty_final/`: NNCTL + arbiter, RMs A/B/C; all four runs WNS +17.178 ns,
  WHS +0.021 ns, 0 failing endpoints; `pr_verify` passes). All results in
  `doc/STAGE2_RESULTS.md`:
  - every RM bit-exact over both paths; inference A 550 (APU) / 958 (AXI), C 586 / 994;
  - swap test A -> C -> B -> grey -> A and a TCK sweep (16 swaps): bad = 0;
  - 600 NNCTL ops from the JTAG-to-AXI master while the CPU's APU loop ran: all right.
  - The first swap-test loop (70 s) ended before the first swap: under load Vivado's
    hardware manager takes up to 60 s to open. `stage2_eval.sh` now runs 160 s / 420 s
    loops.
- 2026-09-30 — **Step 9b done: steps 4, 5 and 9 with timing closed** (DFX build on
  the step-0 core, `DFX=1 NN_RMS="a b"`, kept in `hw/xilinx/build_dfx_s0/`).

  ```
  impl_1 / impl_b / impl_grey: WNS +15.506 ns, WHS +0.023 ns, 0 failing endpoints
  pr_verify: impl_b and impl_grey compatible with impl_1
  ```

  - **Board** (Arty, full bitstream with RM A):
    - `ae_opt`: 103,419 + 63,813 = 167,232 cycles/window, bit-exact.
    - `ae_coproc`: PASS, bit-exact in both passes. Registers: feature 103,859 +
      inference 550 (RM busy 391) = 104,409 cycles/window. NNMEM: 105,013 + 1,035.
      Same as steps 4 and 5.
    - Swap test (`coproc_loop` running, OpenOCD stopped, 30 MHz TCK, 10 s between
      swaps, `sw/host/board_jtag.sh swap`): A → B → greybox → A, **bad = 0**, 906,891
      checked inferences, CPU never reset. `program_hw_devices` 182-189 ms, RP
      decoupled 498-570 ms per swap; greybox answers NN_ERR_NO_RM ~118,300/s.
  - **Tooling for the evaluation.** `sw/host/uart_log.py` (UART with host time),
    `sw/host/board_jtag.sh` (program / run / start / swap), `scripts/utils/swap_sequence.tcl`
    (a swap sequence with a timeline in one Vivado session), `keep_build.sh` +
    `report_runs.tcl` (keep a build with per-run and Pblock reports),
    `sw/host/stage2_collect.py` (area and timing from the reports).
  - `open_hw_manager.tcl` needs the probe file of the build that is on the board
    (the VIO decouple probe): with a kept build, pass `XILINX_BITSTREAM` and
    `XILINX_PROBE_LTX` (`board_jtag.sh` does).
- 2026-09-24 — Stage 2 planned with the owner (decisions in §1).
  - **Repository.** New repository from upstream `board/arty-a7` `f2cca54`, plus Stage 1's
    build fixes, A7-35T retarget and CDMA removal (tree identical to Stage 1 `f1b8022`
    apart from the doc), plus the AE kernel and `ae_opt`.
  - **Probed:** DFX is accepted on the part; clock-region resources and Stage 1 fill are
    in §2.
- 2026-09-25 — **Steps 7-9 done: model swap by partial reconfiguration, on the
  board.** Kept in `hw/xilinx/build_dfx1/`.
  - **Build flow.** `DFX=1 NN_RMS="a b" make xilinx`. `build_bitstream.tcl` runs lint
    and elaboration with RM A in `sources_1`, then sources `synth/tcl/dfx_setup.tcl`:
    - `PR_FLOW`, and `create_partition_def nn_pd -module nn_rp`;
    - `rm_a` via `-define_from nn_rp` (it takes RM A's weight package and `nn_rp.sv`;
      the shared `nn_coproc_pkg.sv` stays in static and a copy goes into the RM);
    - `rm_b` with its own files, and configurations cfg_a / cfg_b / cfg_grey;
    - child runs `impl_b` and `impl_grey` under `impl_1`.

    Out-of-context synthesis runs for each RM, then `pr_verify -full_check`. Step 7
    (a Pblock-only build) was merged into this one.
  - **Pblock** (`synth/constraints/nn_rp_pblock.xdc`): `SLICE_X36Y0:SLICE_X57Y49` +
    DSP column 1 + RAMB column 1, the full height of clock region X1Y0, where the
    step-6 build had put most of the RP anyway. `SNAPPING_MODE ON` snaps it to 1,000
    slices; `RESET_AFTER_RECONFIG`.
  - **Results.**

    ```
    pr_verify: impl_b and impl_grey compatible with impl_1 (189 partition pins,
               28,429 static cells, 358,157 static pips compared)
    Pblock (RM A): LUT 2,382 / 4,000 (59.6%), FF 2,171 / 8,000, slices 890 / 1,000, DSP 12 / 20
    whole design: slices 6,100, LUT functions 15,930, BRAM 26.5, DSP 17
    timing (all three runs): WNS +13.672 ns, WHS -0.184 ns, 26 endpoints,
      every one static -> core (clock gate); paths through the RP pins:
      setup >= +25.7 ns, hold >= +0.084 ns (A) / +0.110 ns (B)
    partial bitstreams: 495,067 bytes each (rm_a, rm_b, greybox)
    ```

  - **Partial loading.** `make -C hw/xilinx program_partial NN_PARTIAL=<partial.bit>
    [XILINX_JTAG_FREQ=<Hz>]` (`scripts/utils/program_partial.tcl`): decouple →
    `program_hw_devices` → refresh → recouple. First version: Vivado segfaulted on
    the recouple because `program_hw_devices` invalidates the VIO objects; they are
    now looked up again after programming.

    ```
    TCK       program_hw_devices (495,067 B)
     5 MHz    845-858 ms
    15 MHz    311 ms
    30 MHz    173-180 ms
    ```

  - **Board.** Full bitstream (static + RM A); `coproc_loop` started with `gdb_start`
    and running the whole time; OpenOCD stopped; partials loaded from the host. The
    CPU was never reset or reloaded.
    - First run (5 MHz). Phases: A → (stuck decoupled by the crashing first script
      version) → manual recouple: A → B → greybox → A.
      - B: RM_ID `0x4E4E0062`, ~18,570 inferences/s, all matching **RM B's** golden
        scores.
      - Greybox: every request answered `NN_ERR_NO_RM` at once (~115,900/s), no
        hang.
      - About 1.1 s of `NN_ERR_DECOUPLED` answers per swap.
      - **bad = 0** over the whole run: `done: ok=1,749,030 bad=0, RESULT: PASS`.
    - Second run (fast TCK): A → B (15 MHz) → A (30 MHz) → B (30 MHz): bad = 0 in
      every phase. The decoupled window per swap is about 0.3-0.65 s, most of it VIO
      and refresh overhead in Vivado.
    - The one `err` per run falls on a swap boundary: INFO was read while decoupled
      and the score after recoupling, so no table applied. It is a monitor
      bookkeeping artifact, not a wrong result.
- 2026-09-24 — **Step 6 done** (board; kept in `hw/xilinx/build_step6_decouple/`, with
  the routed checkpoint for floorplanning).
  - **Decouple wiring.** The VIO's spare `probe_out1` is now `nn_decouple`, which drives
    `decouple_i` of the shim. The timeout and the RP reset were already in the shim
    (step 2).
  - **Host side.**
    - `make -C hw/xilinx coproc_decouple VALUE=0|1` (`scripts/utils/coproc_decouple.tcl`)
      sets the bit.
    - `make -C hw/xilinx gdb_start EXAMPLE=<x>` loads a program and leaves it running
      (`monitor resume` + `disconnect`; a plain GDB `detach` leaves the core halted), so
      that OpenOCD can release the cable for Vivado.
  - **`sw/SoC/examples/coproc_loop` (the swap monitor).** Inference on the 8 golden
    feature vectors in a loop. Each result is checked against the golden table of the
    RM that answers (INFO RM_ID + CRC). One line per second counts ok / bad / each
    error code.
  - **Build.**

    ```
    Slices 6,450 (79.1%)   WNS +12.889 ns   WHS -0.181 ns, 14 endpoints (into the core, clock gate)
    ```

  - **Board.**
    - t=1-18: RM A, about 19,060 checked inferences/s, 0 bad.
    - t=19-38, decoupled from the host: every answer `NN_ERR_DECOUPLED` (about
      119,700/s), 0 bad, no hang, INFO reports the decoupled state.
    - From t=39, recoupled: RM A again, 0 bad.
    - GDB then halted the running core (in `main`), read a variable and resumed it,
      and the monitor carried on.
    - The ~20 s decoupled window is the time the VIO script takes to open the hardware
      manager.
- 2026-09-24 — **Step 5 done** (board; kept in `hw/xilinx/build_step5_nnmem/`, RM A).
  - **Config.** `NNMEM_0` is a 32 KiB MBUS range at `0x0005_0000` (`config_mbus.csv`),
    handled by the new `peripherals/nnmem.py`:
    - registered in the factory, and a legal MBUS name on embedded only;
    - main clock domain;
    - `config_ip()` writes the depth into `ips/embedded/xlnx_nnmem_0/config.tcl`.

    `make config` adds the crossbar port (MBUS 4 SI / 6 MI), the `NNMEM_0` linker
    region and `_peripheral_NNMEM_0_*`.
  - **RTL.** Port A: `xlnx_nnmem_0` (`axi_bram_ctrl`, AXI4, single BRAM port, external
    memory). Storage: `coproc/nn_mem_tdp.sv` (inferred true dual-port RAM, byte
    enables, read-first). Port B: `nn_coproc_u`. Under `` `ifdef EMBEDDED `` in
    `simplyv.sv`.
  - **Build.**

    ```
    Slices 6,457 (79.2%)   LUT functions 16,199   BRAM 26.5 (NNMEM 8 RAMB36)   DSP 17
    nnmem_ctrl_u 279 LUT, nn_coproc_u 2,746 LUT / 2,430 FF / 12 DSP
    WNS +13.989 ns   WHS -0.057 ns, 5 endpoints (all into the core, clock gate)
    ```

  - **Board.** `ae_coproc` gives RESULT: PASS, bit-exact in both passes. The NNMEM
    pass: the golden windows are copied into NNMEM; features are extracted from there;
    the CPU stores the 11 feature words into NNMEM; RUN reads them over port B and
    writes recon + score back into NNMEM, and the CPU checks all of them.

    ```
    per window               via registers (WRF2)     via NNMEM
    feature extraction       103,854 (BRAM_0)         105,013 (window in NNMEM)
    inference                    555                    1,035 (11 stores + RUN + WAIT)
    total                    104,409                  106,048
    ```

    For inference alone the register path is cheaper: 11 bus stores cost more than
    11 co-processor instructions, and the RM adds load/store phases. NNMEM pays off
    once the co-processor reads the raw window itself (step 11).
- 2026-09-24 — **Step 4 done: first Stage 2 result** (RM A built into the static
  design, `NN_RM=a`, kept in `hw/xilinx/build_step4_rma/`).
  - **Build.**

    ```
    Slices 6,052 / 8,150 (74.3%)   LUT functions 15,500   BRAM 18.5   DSP 17 (12 in the RM)
    nn_coproc_u 2,565 LUT, 2,295 FF, 12 DSP   (shim 82 LUT; nn_rp 2,483 LUT, 2,139 FF)
    WNS +13.666 ns   WHS -0.276 ns, 43 endpoints, THS -3.326 ns
    ```

  - **Hold.** All 43 failing endpoints are paths **into the core**, with 1.7-3.1 ns of
    clock skew from the simulation clock gate:
    - 21 from the co-processor's result register (`apu_result_o` → EX `apu_result_q`);
    - 18 from the MBUS crossbar into instruction fetch and load data;
    - 3 from CLINT/PLIC → `irq_q` (worst: CLINT, −0.276 ns);
    - 1 from the core's AXI bridge.

    None is inside the co-processor. The fix is step 0 (the owner's), so the numbers
    below are **provisional until timing is closed**, although they are bit-exact.
  - **First attempt.** It stopped at the build's lint gate: ASSIGN-2, mixed signedness
    in the score adder (`116ef0f`).
  - **Board.** `ae_coproc` (feature extraction on the CPU, inference = 11 × WRF2 + RUN
    + WAIT, CPU `infer()` in the same loop for reference) gives **RESULT: PASS**. All
    8 golden windows match RM A's expected score and recon, and the co-processor's
    recon equals the CPU's bit for bit. INFO: shim `0x4E4E0102`, RM_ID `0x4E4E0061`,
    CRC `0xA57A46CB`, caps `0x00080001` (8 MACs).

    ```
    per window (8 golden windows)     cycles
    feature extraction (CPU)         103,866
    inference, co-processor              550   (RM busy 391; the rest is 11 WRF2 + RUN + WAIT)
    inference, CPU infer()            64,000
    inference speed-up                116.4x
    window: 104,416 vs 167,866        1.60x
    ```

    Feature extraction and `infer()` cost slightly more here than in `ae_opt` (103,419
    and 63,813): a different binary, so a different code layout. The window is now
    bounded by feature extraction, as planned; that is step 11's target.
- 2026-09-24 — **Step 2 done** (board).
  - **Wiring.** `custom_top_wrapper.sv` gets `COPROC=1` and `coproc_*` ports.
    `rv_socket.sv` carries them, tied off for every other core. `simplyv.sv`
    instantiates `nn_coproc_u` (shim + RP) on `MBUS_clk`, reset with the core; decouple
    and NNMEM are not connected yet.
  - **RM selection.** `add_xilinx_sources.tcl` selects the RM with `NN_RM`: `echo` is the
    default; `a`/`b` use `nn_ae/nn_rp.sv` + `rm_<x>/nn_weights_pkg.sv`.
  - **Build** (echo RM, kept in `hw/xilinx/build_step2_echo/`):

    ```
    Slices 5,161 (63.3%)   LUT functions 13,150 (+852 vs step R)   BRAM 18.5   DSP 5
    nn_coproc_u 216 LUT (shim 83, echo RM 133), 241 FF
    WNS +12.648 ns   WHS -0.062 ns, 1 endpoint: the known CLINT -> irq_q path (clock gate)
    ```

    No new hold violations from the APU paths.
  - **Board.** `coproc_echo` gives RESULT: PASS:
    - shim INFO `0x4E4E0102`;
    - 1,000 random ops, a chain, and `jalr` after a 300-cycle op;
    - DELAY 2000 takes 2,022 cycles;
    - HANG gets `0x80000001` after 4,106 cycles, and the RM recovers;
    - a dependent short op costs 20 cycles (8 in simulation: here the loop's fetches go
      through MBUS).

    `ae_opt` on the same bitstream: 103,419 + 63,813 = **167,232**, bit-exact
    (unchanged).
- 2026-09-24 — **Step 3 done** (simulation).
  - **Exporter.** `sw/host/rm_common.py` (run with the reference's venv) writes three
    files per RM: `rm_<x>/nn_weights_pkg.sv`, `hw/sim/coproc_rm/vectors_<x>.txt`
    (regenerate with `make vectors`, not committed) and
    `ae_common/golden_rm_<x>.h`.
    - It uses the reference's own `build()`/`int_forward()`, with C's int16 cast of
      the last layer.
    - It asserts: RM A equals `weights_i12.h`; 12-bit weights; multipliers in
      [0, 2^31); the accumulator and the score fit int32; L3 fits int16 on the
      dataset.
  - **RM B choice.** RM B is `models/quantized/daeparam_mxfp8_e4m3.pt`: 1,333 of 1,760
    lane-ROM codes differ from A, and all 8 golden scores differ (6,722 13,820 5,349
    6,952 4,943 4,718 15,261 16,543 vs A's 6,454 14,384 4,578 7,270 4,673 4,829
    15,279 18,628). `daeparam_int10.pt` was the first candidate, but it gives the
    same score as A on golden window 2 (4,578), so a swap would be invisible there.
    **Owner to confirm.**
  - **RTL.** `coproc/nn_ae/nn_rp.sv`, shared by every network RM. The weights come
    from `rm_<x>/nn_weights_pkg.sv`.
    - Datapath: 8 output-stationary MAC lanes (ROM depth 220 per lane, 12 passes) and
      one pipelined requantization unit that also adds the bias.
    - Ops: WRF2/RUN/STAT/WAIT/RDO/INFO, including RUN from and to NNMEM (bus
      address; 0 = feature registers / no store).
  - **Unit testbench** (`hw/sim/coproc_rm`, `make NN_RM=a|b`): shim + RM through the
    APU handshake. For both RMs, every vector passes, bit-exact:
    - all 2,166 hop-104 windows: score, all 21 recon, latent pair;
    - 4,096 random int16 feature vectors (clamps, ReLU and the int16 cast);
    - the first 200 vectors again through NNMEM (source and destination);
    - the error answers.
  - **Checks on the checks.** A corrupted recon value and a corrupted score in the
    vectors are both caught, in the register and in the NNMEM path.
  - **Run length.** 398 cycles from the RUN request to the WAIT answer (391 inside the
    RM), against 63,813 cycles for `infer()` on the CPU.
- 2026-09-24 — **Step 2, simulation part.**
  - **Core patch.** `assets/simplyv_coproc_apu.patch` (6 files), applied by
    `fetch_sources.sh` after the copy.
    - Verilator lint of the patched core: 0 errors for COPROC=0 and 1, and no warning
      the unpatched core does not already have.
    - Found while writing it: FP ops leave `regfile_alu_we` at 0, and so must the
      co-processor op (otherwise the next instruction gets a forwarded stale EX value).
      The plan's table said the opposite and is corrected.
  - **Co-processor RTL.** `hw/xilinx/rtl/coproc/`: `nn_coproc_pkg.sv`,
    `nn_coproc_top.sv` (shim), `rm_echo/nn_rp.sv`.
    - Shim: `gnt` is low only in the 16 reset cycles after a timeout or recouple. While
      decoupled, every request is answered at once, so a reconfiguration can never
      stall the pipeline or GDB.
  - **Integration testbench** (`hw/sim/coproc_core`, `make run [STALL=n]`):
    `cv32e40p_top(COPROC=1)` + shim + echo RM + 64 KiB RAM. Tests:
    - shim and RM INFO;
    - 200 random ops with the result used immediately;
    - a 50-op dependency chain;
    - a load/store mix;
    - `jalr` through rd after a short and after a 300-cycle op;
    - rd=x0 / funct3 / funct7[6] trap as illegal;
    - an IRQ and a debug request during a 3,000-cycle op;
    - an RM that never answers (timeout, then recovery);
    - decouple, and decouple while an op is in flight;
    - the RP memory port (64 words).

    Results:
    - All pass, also with 20/50/80% random grant stalls on both memory ports (3 seeds
      each).
    - A dependent short op costs 8 cycles.
    - With the `jalr` fix reverted the program jumps through a stale rd and never
      finishes, so the fix is needed and the test catches it.
  - **Testbench gotcha.** CV32E40P keeps only `mtvec[31:8]`, so trap entries must be
    256-byte aligned.
- 2026-09-24 — **Step R done.** A full `make xilinx` from a fresh clone (cores fetched
  from the network) reproduces Stage 1's step-0 build exactly:

  ```
  Slices 4,802 / 8,150 (58.9%)   LUT functions 12,298 (59.1%)   FF 10,823
  BRAM 18.5/50   DSP 5/90
  WNS +12.305 ns   WHS -0.168 ns, 1 endpoint (the known CLINT -> irq_q path, clock gate)
  ```

  On the board: `hello_world` stops at `_exit_wfi_ok` and prints "Hello World!". `ae_opt`
  gives feature 103,419 + inference 63,813 = **167,232 cycles/window**, bit-exact. That
  is the Stage 1 number, measured before the step-0 clock-gate change.
- 2026-09-25 — **Step 0 done: clock gate fixed**, same day as `simplyv_ddr`'s (the
  owner reversed the 2026-09-24 "not now" decision for both). Same change as there:
  `cv32e40p_sim_clock_gate.sv` swapped for a pass-through
  `assets/cv32e40p_fpga_clock_gate.sv` by `fetch_sources.sh`, core IP and full
  bitstream rebuilt (`clean_ips/custom_cv32e40p.xci` + `make xilinx`), on top of the
  current tree (NN co-processor + DFX already integrated, so not a Stage-1-clean
  comparison):

  ```
  Slices 5,329 / 8,150 (65.4%)   LUTs 13,691 (65.8%)   FF 11,659
  BRAM 26.5/50   DSP 5/90   BUFGCTRL 7
  WNS +15.279 ns   WHS -0.168 ns -> +0.025 ns, 0 failing endpoints
  No TIMING-14 in the DRC/methodology reports.
  ```

  On the board: `hello_world` reaches `_exit_wfi_ok` and prints "Hello World!";
  `ae_opt` still gives 167,232 cycles/window, bit-exact — unchanged from the
  pre-fix Step R number, as expected (the fix only removes clock-tree logic, it
  doesn't touch the pipeline).
- 2026-09-28 — **Board selection by USB serial**, same change as
  `simplyv_ddr` (its `doc/DDR3_PLAN.md` Log has the details and checks). A
  Nexys A7-100T sits next to the Arty for remote work. Both enumerate as
  "Digilent USB Device", and the old `xilinx_tcf/Digilent/*` index 0 plus
  OpenOCD's description-only match picked whichever board came first.
  `settings.sh` now sets `XILINX_JTAG_SERIAL` per board. `open_hw_manager.tcl`
  (used by `program_bitstream`, `program_partial` and the VIO targets) and
  `openocd.cfg` use it, and `GDB_PORT` selects OpenOCD's GDB port.
- 2026-11-06 — **LiteEth management block in the full design** (branch
  `nexys-liteeth`, `MGMT_LITEETH=1 DFX=1`, the section "LiteEth variant" above).
  First the standalone bring-up in `hw/xilinx/liteeth` (LiteEth core alone 2,339 LUT,
  2,676 FF), then the same core inside `eth_mgmt_top` in place of `mgmt_top`.
  `make -C hw/xilinx/liteeth sim_mgmt` passes (ping, registers, a 255-word MBUS record
  written and read back, ICAP window in order and bit-swapped, UART loopback, SINK).
  Full DFX build (`build_nexys_liteeth`, about 1 h 40 min), compared with
  `build_nexys_step20` (W5500):

  ```
                     LiteEth (mgmt_u)          W5500 (mgmt_u)
  mgmt_u             3,730 LUT  3,604 FF       2,142 LUT  1,549 FF
                     2.5 BRAM36                8 BRAM36
    of which         liteeth_core 2,703 / 2,725    picorv32 1,047 / 524, mgmt_spi 260 / 331
  Whole design       31,192 LUT  27,384 FF     29,607 LUT  25,329 FF
                     35.5 BRAM36  2 MMCM       41 BRAM36  1 MMCM
  WNS +1.192 ns  WHS +0.024 ns, 0 failing endpoints; pr_verify: impl_f and impl_grey
  compatible with impl_1
  RMII (eth_refclk <-> clk_eth_mmcm): in setup +3.717 / hold +0.888,
                                      out setup +11.560 / hold +0.933
  ```

  Critical warnings: the waived INFER-2 in the generated `liteeth_core.v` (added to
  `lint_waived_files` next to `picorv32.v`), plus the ones `build_nexys_step20` already
  has (the Master XDC's 16 switches and LEDs against 4-bit GPIO ports, three IP clock
  XDCs).

  On the board (cable in the Nexys RJ45, host `enp2s0`, `fpga-mgmt` profile unchanged;
  the link comes up about 1 s after programming):

  ```
  ping 192.168.50.20                 0.52 ms average, no loss
  info / icapreg 0x0C / rm           ID "MGEB", IDCODE 13631093, RM_ID 4e4e0071
  run hello_world.elf                3,328 B loaded and verified, "Hello World!", 0.2 s
  speed 4                            7.54 MB/s into the SINK window (W5500: 1.49)
  swap rm_f / rm_q partial           2,756,796 B in 410 / 383 ms, 6.7-7.2 MB/s
                                     (W5500: 1,836 ms, 1.50 MB/s), STAT 56107dfc
  run ae_bench_hls_axi.elf (on Q)    RESULT: PASS, window speed-up 220x
  ```

  ELF loads stay near 1.3-1.4 MB/s: every MBUS record of 255 words waits for its
  read acknowledgement (one round trip per kilobyte).
