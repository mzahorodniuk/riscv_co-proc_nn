#!/bin/bash
# Description: The Stage 2 board evaluation on one kept DFX build (RMs a, b, c +
#              greybox), as recorded in doc/STAGE2_RESULTS.md. Every UART log
#              (with host time) and swap log goes to doc/figures/data/<name>_<tag>.
#              Source settings.sh for the board first (and Vivado's settings64.sh).
#
#   [SKIP_A=1] sw/host/stage2_eval.sh <tag> <kept build> <apu|axi>
#
#   apu: CV32E40P (both paths are measured); axi: a core without the APU (Ibex),
#        only the AXI programs.
#   SKIP_A=1: the bitstream is already on the board and the control and RM A
#        runs are done (continue from RM C).
#
# Sequence: full bitstream (RM A); control ae_opt; per RM (A, then C, then B,
# each loaded as a partial) ae_coproc[_axi] and coproc_bench[_axi]; the swap
# test A -> C -> B -> grey -> A at 30 MHz TCK, 10 s apart, with coproc_loop[_axi]
# running; load time at 5, 10, 15 and 30 MHz (A <-> C, loop running); in apu
# mode, NNCTL traffic from the JTAG-to-AXI master while coproc_loop runs.
set -e
tag=$1
B=$(realpath $2)
mode=$3
HERE=$(dirname $(realpath $0))
ROOT=$(realpath $HERE/../..)
D=$ROOT/doc/figures/data
BOARDSH="$HERE/board.sh"
EX=$ROOT/sw/SoC/examples
mkdir -p $D
sfx=""; [ "$mode" = axi ] && sfx="_axi"

build_loop() {  # coproc_loop[_axi] that runs $1 seconds
    make -C $EX/coproc_loop$sfx clean >/dev/null
    make -C $EX/coproc_loop$sfx DFLAG="-O2 -g -DDURATION_S=$1 $([ "$mode" = axi ] && echo -DNN_BACKEND_AXI)" >/dev/null
}
wait_log() { p=$(cat $1.pid); while kill -0 $p 2>/dev/null; do sleep 1; done; }
only_swap() { $BOARDSH swap $B 0 30000000 $D/swapto_$1_$tag.log $1 >/dev/null; }

for p in ae_opt ae_coproc ae_coproc_axi coproc_bench coproc_bench_axi; do
    make -C $EX/$p >/dev/null
done

if [ -z "$SKIP_A" ]; then
    echo "== program $B"
    $BOARDSH program $B/impl_1/simplyv.bit
    echo "== control"
    $BOARDSH run ae_opt $D/ae_opt_$tag.log 120
    rms="A C B"
else
    rms="C B"
fi

for rm in $rms; do
    r=$(echo $rm | tr A-Z a-z)
    [ $rm = A ] || only_swap $r
    echo "== RM $rm"
    if [ "$mode" = apu ]; then
        $BOARDSH run ae_coproc $D/ae_coproc_${tag}_$rm.log 180
        $BOARDSH run coproc_bench $D/coproc_bench_${tag}_$rm.log 120
    fi
    $BOARDSH run ae_coproc_axi $D/ae_coproc_axi_${tag}_$rm.log 180
    $BOARDSH run coproc_bench_axi $D/coproc_bench_axi_${tag}_$rm.log 120
done

echo "== swap test A -> C -> B -> grey -> A"
only_swap a
build_loop 160
$BOARDSH start coproc_loop$sfx $D/loop_$tag.log 240
$BOARDSH swap $B 10 30000000 $D/swap_${tag}_30mhz.log c b grey a
wait_log $D/loop_$tag.log

echo "== load time vs TCK"
build_loop 420
$BOARDSH start coproc_loop$sfx $D/loop_tck_$tag.log 500
for tck in 5000000 10000000 15000000 30000000; do
    $BOARDSH swap $B 3 $tck $D/swap_${tag}_tck$((tck / 1000000)).log c a c a
done
wait_log $D/loop_tck_$tag.log

if [ "$mode" = apu ] && [ -z "$SKIP_A" ]; then
    echo "== two masters: APU (CPU) + NNCTL (JTAG-to-AXI)"
    build_loop 60
    $BOARDSH start coproc_loop $D/loop_nnctl_$tag.log 120
    (cd $ROOT/hw/xilinx && make nnctl_jtag XILINX_BITSTREAM=$B/impl_1/simplyv.bit XILINX_PROBE_LTX=$B/simplyv.ltx \
        NN_ITER=150) > $D/nnctl_jtag_$tag.vivado 2>&1 || true
    grep "^\[NNCTL\]" $D/nnctl_jtag_$tag.vivado > $D/nnctl_jtag_$tag.log || true
    pkill -x hw_server 2>/dev/null || true
    cat $D/nnctl_jtag_$tag.log
    wait_log $D/loop_nnctl_$tag.log
fi

build_loop 300   # leave the default build behind
echo "== done: $D/*_$tag*"
grep -h "RESULT" $D/*_$tag*.log | sort | uniq -c
