#!/bin/bash
# Description: Keep a finished build under hw/xilinx/<dest>: bitstreams and
#              partial bitstreams per run, the probe file, the build's reports,
#              routed timing summaries, per-run utilization (report_runs.tcl).
#              Run from hw/xilinx with the Vivado environment set up.
# Usage: scripts/utils/keep_build.sh <dest> [build dir, default build]
set -e
dest=$1
build=${2:-build}
[ -n "$dest" ] || { echo "usage: $0 <dest> [build]"; exit 1; }
runs=$build/simplyv.runs
mkdir -p $dest
cp $build/reports/*.rpt $dest/ 2>/dev/null || true
for r in $runs/impl_*; do
    n=$(basename $r)
    mkdir -p $dest/$n
    cp $r/*.bit $dest/$n/ 2>/dev/null || true
    cp $r/*timing_summary_routed.rpt $dest/$n/ 2>/dev/null || true
done
cp $runs/impl_1/simplyv.ltx $dest/simplyv.ltx 2>/dev/null || true
cp $runs/impl_1/simplyv_utilization_placed.rpt $dest/ 2>/dev/null || true
vivado -mode batch -nojournal -nolog -source scripts/utils/report_runs.tcl -tclargs $runs $dest > $dest/report_runs.log 2>&1
ls -R $dest | head -40
