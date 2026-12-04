# Pblock sweep: decisions taken during the unattended run (2026-11-17)

1. **Base project = a copy of `build_nexys_40mhz`** (`hw/xilinx/build_pblock_base`), not a
   fresh base build. It is the bitstream the board runs (40 MHz, LiteEth, RMs Q/F); reusing
   its synthesis saves ~1 h and makes `wide_40` a re-implementation of the deployed design.
   Copied to the same directory depth so the project's relative paths still resolve.
2. **`left3` replaced by `low`.** The left column has one DSP column (20 DSP per clock region),
   so an RP in it alone cannot hold RM F's 72 DSPs without taking all four regions, including
   the configuration sites (ICAP/BSCAN/STARTUP in X0Y1, XADC in X0Y2) and the static IO.
   `low` = X0Y0 + X1Y0 + X1Y1 (5,800 slices, 100 DSP) moves the RP down and left, away from
   the static hub (crossbar, core, NN static shell around slice X34-50, Y100-140).
3. **`hi3` and `tall4` range the PCIe site** (`PCIE_X0Y0`): X1Y3 holds the PCIe hard block
   (slices X66-X71 Y150-Y174 missing) and DRC HDPR-45 asks for it to be in the Pblock.
   After that all six variants pass the HDPR/HDPRA DRCs on the synthesized design.
4. **Synthesis reuse verified.** Rehearsal up to opt_design with `tight2`: the synth
   checkpoint's mtime unchanged, impl_1 parsed the new Pblock XDC. `NEEDS_REFRESH` is
   read-only in Vivado 2024.2, so the XDCs are just marked implementation-only.
5. **Only `impl_*` runs are launched**: the project also holds out-of-context RM runs
   (`rm_q_impl_1`, `rm_f_impl_1`) that the DFX flow does not need.
6. **Board tests after all 40 MHz builds, before the 45 MHz probes**: every variant is
   measured with no Vivado job running (same host conditions for swap timing), and board
   data comes before the lower-priority probe and tool-variation runs. Campaign N = 5
   (not 3: a full test is ~4 min), plus 10 timed swaps of each partial.
7. **Deadline 09:00**: runs that would not finish by then (estimate 40 min each) are skipped,
   lowest priority last in the list: tool-variation runs and the narrow3 probe.
8. **Slower machine than planned (02:05).** Six orphaned Vivado `cs_server` daemons (left by
   earlier hardware-manager sessions, sockets in CLOSE-WAIT, started 13-16 Nov) spin at ~50 %
   CPU each, so the 4-core host has ~1 core free: `wide_40` took 55 min of implementation
   (impl_1 30 min, children 24 min) instead of ~23 min. Killing them was not permitted to the
   unattended session, so they are left for the user (`pkill -x cs_server` is safe when no
   Vivado hardware session is open). The driver was restarted with a 2.5 h per-run timeout,
   a 75 min run estimate for the deadline check, and no retry after a timeout. Expected
   effect: the five other 40 MHz variants plus board tests fit by ~09:00; the 45 MHz probes
   and tool-variation runs will be skipped by the deadline rule.
   Build times in the results are therefore not comparable to earlier builds; compare them
   between variants only.
9. **The run continues past 09:00 (07:37).** `low_40` took 115 min (impl_1 89 min: the
   Pblock in X0Y0 pushes the static logic up and the placer works harder), so `narrow3_40`
   started at 07:37, inside the deadline check (start + 75 min estimate). The deadline only
   stops new *builds*: the board tests still run after narrow3, sequentially as planned
   (no board test in parallel with a Vivado job, so swap timing is measured under the same
   host load for every variant). The 45 MHz probes and tool-variation runs are skipped.
10. **Static-hub positions per variant** come from each variant's RM Q routed checkpoint
   (`device_geometry.tcl`, run at `nice 19` while narrow3 builds), so the floorplan figure
   shows where the placer actually put the crossbar and the core in that build.
11. **Campaign results are counted from `campaign.log`, not from the summary line.** The
   summary's "3 lines with a non-PASS" comes from `test_nexys_40mhz.sh` counting with
   `grep -cE ':(FAIL|ERROR|)( |$)'`; on this host `grep` is ugrep, which rejects the empty
   alternative and prints 3 error lines. The deployed build's summary (16 Nov) has the same 3.
   `pblock_collect.py` counts the `ae_bench_*:<result>` tokens instead (wide: 40 of 40 PASS).
   The test script was not changed during the run (the driver was executing it).
12. **Results page and repo copy (09:30).** The full `timing_summary_routed.rpt` files (3 MB
   each, 18 of them) are left in `hw/xilinx/build_pblock_sweep/runs/` and not copied here;
   the per-run `m_timing_clk40.rpt` (10 worst clk_40 paths) and `metrics.txt` are.
   Static-hub positions on the page are slice centroids from each variant's RM Q routed
   checkpoint, taken after the board phase.
