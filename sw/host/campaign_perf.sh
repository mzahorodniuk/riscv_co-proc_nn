#!/bin/bash
# Description: Performance campaign of step 18: how much faster the co-processor
#              (RMs F and Q, and A/H for comparison) makes the window than the
#              core alone, on one core of the SoC, N runs of every program.
#              Everything over Ethernet (management controller); MicroBlaze-V
#              programs are loaded through XSDB. Raw logs go to
#              <out>/<core>/<rm>/<program>/run_NN.log (<rm> = cpu for the CPU
#              baseline); perf_report.py turns them into tables.
#              Source settings.sh for the Nexys and Vivado's settings64.sh first.
#
#   sw/host/campaign_perf.sh <core> <kept build> <out_dir> <rm>...
#
#   core: cv32e40p (APU and NNCTL programs) | ibex | picorv32 | mbv (NNCTL only)
#   Programs: ae_qonnx (CPU baseline: the same QONNX network and features on the
#   core); per RM ae_coproc[_axi] (inference), ae_feat[_axi] (whole window from
#   raw samples), coproc_bench[_axi] (cost per op).
#   N=<runs> (default 10).
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
core=$1; B=$(realpath $2); OUT=$(realpath -m $3); shift 3; RMS="$@"
N=${N:-10}
EX=$ROOT/sw/SoC/examples
NET="python3 $HERE/netboard.py"
[ -n "$RMS" ] || { echo "usage: $0 <core> <kept build> <out_dir> <rm>..."; exit 1; }

case $core in
    cv32e40p) progs="ae_coproc ae_coproc_axi ae_feat ae_feat_axi coproc_bench coproc_bench_axi"; swcore= ;;
    ibex|mbv) progs="ae_coproc_axi ae_feat_axi coproc_bench_axi"; swcore= ;;
    picorv32) progs="ae_coproc_axi ae_feat_axi coproc_bench_axi"; swcore=picorv32 ;;
    *) echo "core: cv32e40p | ibex | picorv32 | mbv"; exit 1 ;;
esac
mkdir -p $OUT/$core
log() { echo "$(date -Is) $core $*" | tee -a $OUT/campaign.log; }
result() { grep -aoE 'RESULT: [A-Z]+' $1 2>/dev/null | tail -1 | awk '{print $2}'; }

# Software for this core (libraries too: CORE=picorv32 has no C extension)
make -C $ROOT/sw/SoC/lib/tinyio clean > /dev/null; make -C $ROOT/sw/SoC/lib/simplyv clean > /dev/null
make -C $ROOT/sw/SoC lib CORE=$swcore > /dev/null
for p in ae_qonnx $progs; do
    make -C $EX/$p clean > /dev/null; make -C $EX/$p CORE=$swcore > /dev/null
done
log "software built (CORE=${swcore:-default}): ae_qonnx $progs"

# One run of program $1 into log $2
if [ $core = mbv ]; then
    pgrep -x hw_server > /dev/null || { hw_server -s tcp::3121 > $OUT/$core/hw_server.log 2>&1 & sleep 5; }
    run1() {
        $NET uart --out $2 --until "RESULT:" --timeout 300 > /dev/null 2>&1 &
        local up=$!
        sleep 2
        (cd $ROOT/hw/xilinx && timeout 180 xsdb scripts/load_binary/xsdb_run_elf.tcl $EX/$1/bin/$1.elf) > /dev/null 2>&1
        wait $up || true
    }
else
    run1() { timeout 600 $NET run $EX/$1/bin/$1.elf --out $2 > /dev/null 2>&1 || true; }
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

$ROOT/sw/host/board.sh program $B/impl_1/simplyv.bit > $OUT/$core/program.log 2>&1
sleep 3
$NET socreset > /dev/null
# socreset leaves the core held (and the RP decoupled); netboard.py run releases it,
# XSDB does not
[ $core = mbv ] && $NET release > /dev/null
$NET uart --out $OUT/$core/backlog.log --timeout 3 > /dev/null 2>&1 || true
log "programmed $B/impl_1/simplyv.bit, RM_ID $($NET rm 2>&1)"

runs cpu ae_qonnx
for rm in $RMS; do
    part=$(ls $B/impl_*/*_rm_${rm}_partial.bit | head -1)
    log "swap to $rm: $($NET swap $part 2>&1 | tail -1)"
    runs $rm $progs
done
[ $core = mbv ] && pkill -x -u $(id -u) hw_server || true
log "done"
