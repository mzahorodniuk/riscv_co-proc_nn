#!/bin/bash
# Description: Repeatability campaign for the co-processor system (CV32E40P + NN
#              co-processor in the DFX partition, step 11 RMs with feature
#              extraction), N runs of every test on one kept DFX build. Raw logs
#              go to <out>/<test>/run_NN.log; campaign_stats.py turns them into
#              tables. Source settings.sh for the board first (and Vivado's
#              settings64.sh); with a screen session on the UART, set UART_SCREEN.
#
#   sw/host/campaign_coproc.sh <kept build> <out_dir> [tests]
#
#   tests (default "c1 c2 c3 c5"):
#     c1  ae_opt (CPU control)
#     c2  ae_coproc, ae_coproc_axi, coproc_bench, coproc_bench_axi on RM A
#     c3  ae_feat, ae_feat_axi on RM A, then C, then B (each loaded as a partial)
#     c5  swap test: >= N partial reconfigurations (C, B, grey, A in turn, 5 s
#         apart, 30 MHz TCK) while coproc_loop_feat checks every window
#   N=<runs> (default 30); EXAMPLES=<dir> takes the programs from another tree.
set -u
B=$(realpath $1)
OUT=$(realpath -m $2)
TESTS=${3:-"c1 c2 c3 c5"}
N=${N:-30}
HERE=$(dirname $(realpath $0))
BOARDSH=$HERE/board.sh
export EXAMPLES=${EXAMPLES:-$(realpath $HERE/../SoC/examples)}
mkdir -p $OUT
echo "$(date -Is) start N=$N tests=$TESTS build=$B examples=$EXAMPLES" >> $OUT/campaign.log

note() { echo "$(date -Is) $*" | tee -a $OUT/campaign.log; }
result() { grep -oE 'RESULT: [A-Z]+' $1 2>/dev/null | tail -1 | awk '{print $2}'; }
swap_to() { $BOARDSH swap $B 0 30000000 $OUT/swapto_$1_$2.log $1 > /dev/null; }

# N runs of each program in turn: <test dir suffix> <program>...
runs() {
    local sfx=$1; shift
    for p in "$@"; do mkdir -p $OUT/$p$sfx; done
    for i in $(seq -w 1 $N); do
        local line=""
        for p in "$@"; do
            $BOARDSH run $p $OUT/$p$sfx/run_$i.log 180 > /dev/null
            line="$line $p$sfx:$(result $OUT/$p$sfx/run_$i.log)"
        done
        note "run $i$line"
    done
}

for p in ae_opt ae_coproc ae_coproc_axi coproc_bench coproc_bench_axi ae_feat ae_feat_axi; do
    make -C $EXAMPLES/$p > /dev/null
done

$BOARDSH program $B/impl_1/simplyv.bit > $OUT/program.log 2>&1
note "program $(grep -c 'End of startup status: HIGH' /tmp/claude_program.log) (RM A)"

for t in $TESTS; do
case $t in
c1) runs "" ae_opt ;;
c2) runs "" ae_coproc ae_coproc_axi coproc_bench coproc_bench_axi ;;
c3)
    for rm in a c b; do
        [ $rm = a ] || { swap_to $rm c3; note "swap to $rm: $(cat $OUT/swapto_${rm}_c3.log | grep -c programmed) programmed"; }
        runs _$rm ae_feat ae_feat_axi
    done
    swap_to a c3
    note "swap to a: $(grep -c programmed $OUT/swapto_a_c3.log) programmed"
    ;;
c5)
    # 8 rounds of C, B, grey, A: 32 swaps, 5 s apart
    seq32=$(for r in $(seq 1 8); do echo -n "c b grey a "; done)
    mkdir -p $OUT/swap
    make -C $EXAMPLES/coproc_loop_feat clean > /dev/null
    make -C $EXAMPLES/coproc_loop_feat DFLAG="-O2 -g -DNN_LOOP_FEAT -DDURATION_S=300" > /dev/null
    # The monitor must be running before the first swap: OpenOCD has failed to come
    # up once right after a swap released the cable, so check and retry once
    for try in 1 2; do
        $BOARDSH start coproc_loop_feat $OUT/swap/loop_feat.log 420
        [ -s $OUT/swap/loop_feat.log.pid ] && grep -q "_exit_wfi\|Continuing\|monitor resume\|Transfer rate" $OUT/swap/loop_feat.log.gdb 2>/dev/null && break
        note "swap: monitor did not start (try $try)"
        $BOARDSH openocd_stop; pkill -x hw_server 2>/dev/null; sleep 5
    done
    $BOARDSH swap $B 5 30000000 $OUT/swap/swap.log $seq32 > /dev/null
    p=$(cat $OUT/swap/loop_feat.log.pid); while kill -0 $p 2>/dev/null; do sleep 2; done
    make -C $EXAMPLES/coproc_loop_feat clean > /dev/null   # leave the default build behind
    make -C $EXAMPLES/coproc_loop_feat > /dev/null
    note "swap: $(grep -c programmed $OUT/swap/swap.log) partials; $(grep -E '^[0-9]+ done:' $OUT/swap/loop_feat.log | cut -d' ' -f2-) $(result $OUT/swap/loop_feat.log)"
    ;;
esac
done
$BOARDSH openocd_stop
note "done"
