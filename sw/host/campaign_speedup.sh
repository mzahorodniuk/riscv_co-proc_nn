#!/bin/bash
# Description: Speed-up campaign: RMs F and Q against the core alone,
#              N runs per program, over Ethernet (board_w5500.py, or $NET).
#
# Usage:
#   sw/host/campaign_speedup.sh <core> <kept build> <out_dir> <rm>...
#
#   <core>    cv32e40p (APU and AXI) | ibex | picorv32 | mbv (AXI only)
#   programs  ae_bench_<cpu|hls>_<apu|axi> (sw/SoC/examples/ae_bench)
#
# Env:    N=<runs>  runs per program (default 10)
# Output: <out_dir>/<core>/<rm>/<program>/run_NN.log; tables: campaign_speedup_report.py
# Needs:  settings.sh and Vivado's settings64.sh sourced.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
core=$1; B=$(realpath $2); OUT=$(realpath -m $3); shift 3; RMS="$@"
N=${N:-10}
EX=$ROOT/sw/SoC/examples
NET=${NET:-python3 $HERE/board_w5500.py}   # board_liteeth.py for the MGMT_LITEETH build
[ -n "$RMS" ] || { echo "usage: $0 <core> <kept build> <out_dir> <rm>..."; exit 1; }

case $core in
    cv32e40p) progs="ae_bench_cpu_apu ae_bench_cpu_axi ae_bench_hls_apu ae_bench_hls_axi"; swcore= ;;
    ibex|mbv) progs="ae_bench_cpu_axi ae_bench_hls_axi"; swcore= ;;
    picorv32) progs="ae_bench_cpu_axi ae_bench_hls_axi"; swcore=picorv32 ;;
    *) echo "core: cv32e40p | ibex | picorv32 | mbv"; exit 1 ;;
esac
mkdir -p $OUT/$core
log() { echo "$(date -Is) $core $*" | tee -a $OUT/campaign.log; }
result() { grep -aoE 'RESULT: [A-Z]+' $1 2>/dev/null | tail -1 | awk '{print $2}'; }

# Software for this core (libraries too: CORE=picorv32 has no C extension)
make -C $ROOT/sw/SoC/lib/tinyio clean > /dev/null; make -C $ROOT/sw/SoC/lib/simplyv clean > /dev/null
make -C $ROOT/sw/SoC lib CORE=$swcore > /dev/null
make -C $EX/ae_bench clean > /dev/null
for p in $progs; do      # ae_bench_<feat>_<backend>
    f=${p#ae_bench_}
    make -C $EX/ae_bench FEAT=${f%_*} BACKEND=${f#*_} CORE=$swcore > /dev/null
done
log "software built (CORE=${swcore:-default}): $progs"
elf() { echo $EX/ae_bench/bin/$1.elf; }

# One run of program $1 into log $2
if [ $core = mbv ]; then
    pgrep -x hw_server > /dev/null || { hw_server -s tcp::3121 > $OUT/$core/hw_server.log 2>&1 & sleep 5; }
    run1() {
        $NET uart --out $2 --until "RESULT:" --timeout 300 > /dev/null 2>&1 &
        local up=$!
        sleep 2
        (cd $ROOT/hw/xilinx && timeout 180 xsdb scripts/load_binary/xsdb_run_elf.tcl $(elf $1)) > /dev/null 2>&1
        wait $up || true
    }
else
    run1() { timeout 600 $NET run $(elf $1) --out $2 > /dev/null 2>&1 || true; }
fi
runs() {     # <rm> <program>...
    local rm=$1; shift
    for p in "$@"; do mkdir -p $OUT/$core/$rm/$p; done
    for i in $(seq -w 1 $N); do
        local line=""
        for p in "$@"; do
            run1 $p $OUT/$core/$rm/$p/run_$i.log
            line="$line $p:$(result $OUT/$core/$rm/$p/run_$i.log)"
        done
        log "$rm run $i$line"
    done
}

$ROOT/sw/host/board_jtag.sh program $B/impl_1/simplyv.bit > $OUT/$core/program.log 2>&1
sleep 3
$NET socreset > /dev/null
# socreset leaves the core held (and the RP decoupled); board_w5500.py run releases it,
# XSDB does not
[ $core = mbv ] && $NET release > /dev/null
$NET uart --out $OUT/$core/backlog.log --timeout 3 > /dev/null 2>&1 || true
log "programmed $B/impl_1/simplyv.bit, RM_ID $($NET rm 2>&1)"

for rm in $RMS; do
    part=$(ls $B/impl_*/*_rm_${rm}_partial.bit | head -1)
    log "swap to $rm: $($NET swap $part 2>&1 | tail -1)"
    runs $rm $progs
done
[ $core = mbv ] && pkill -x -u $(id -u) hw_server || true
log "done"
