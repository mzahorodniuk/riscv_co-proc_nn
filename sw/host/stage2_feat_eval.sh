#!/bin/bash
# Description: Step 11 board sequence (feature extraction in the RM) on one kept
#              DFX build (RMs a, b, c + greybox), CV32E40P. Every UART log (with
#              host time) and swap log goes to doc/figures/data/<name>_<tag>.
#              Source settings.sh for the board first (and Vivado's settings64.sh).
#
#   sw/host/stage2_feat_eval.sh <tag> <kept build>
#
# Sequence: full bitstream (RM A); control ae_opt; ae_coproc on RM A (the
# step-4 path still works); per RM (A, then C, then B, each loaded as a
# partial) ae_feat and ae_feat_axi; the swap test A -> C -> B -> grey -> A at
# 30 MHz TCK, 10 s apart, with coproc_loop_feat (raw windows) running.
set -e
tag=$1
B=$(realpath $2)
HERE=$(dirname $(realpath $0))
ROOT=$(realpath $HERE/../..)
D=$ROOT/doc/figures/data
BOARDSH="$HERE/board.sh"
EX=$ROOT/sw/SoC/examples
mkdir -p $D

wait_log() { p=$(cat $1.pid); while kill -0 $p 2>/dev/null; do sleep 1; done; }
only_swap() { $BOARDSH swap $B 0 30000000 $D/swapto_$1_$tag.log $1 >/dev/null; }

for p in ae_opt ae_coproc ae_feat ae_feat_axi; do
    make -C $EX/$p >/dev/null
done

echo "== program $B"
$BOARDSH program $B/impl_1/simplyv.bit
echo "== control"
$BOARDSH run ae_opt $D/ae_opt_$tag.log 120
$BOARDSH run ae_coproc $D/ae_coproc_${tag}_A.log 180

for rm in A C B; do
    r=$(echo $rm | tr A-Z a-z)
    [ $rm = A ] || only_swap $r
    echo "== RM $rm"
    $BOARDSH run ae_feat $D/ae_feat_${tag}_$rm.log 180
    $BOARDSH run ae_feat_axi $D/ae_feat_axi_${tag}_$rm.log 180
done

echo "== swap test A -> C -> B -> grey -> A, raw windows"
only_swap a
make -C $EX/coproc_loop_feat clean >/dev/null
make -C $EX/coproc_loop_feat DFLAG="-O2 -g -DNN_LOOP_FEAT -DDURATION_S=160" >/dev/null
$BOARDSH start coproc_loop_feat $D/loop_feat_$tag.log 240
$BOARDSH swap $B 10 30000000 $D/swap_feat_${tag}_30mhz.log c b grey a
wait_log $D/loop_feat_$tag.log

make -C $EX/coproc_loop_feat clean >/dev/null   # leave the default build behind
make -C $EX/coproc_loop_feat >/dev/null
echo "== done: $D/*_$tag*"
grep -h "RESULT" $D/*_$tag*.log | sort | uniq -c
