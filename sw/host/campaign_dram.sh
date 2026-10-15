#!/bin/bash
# Description: Repeatability campaign for the Stage 1 DRAM system (CV32E40P + MIG
#              DDR3 + System Cache on the Arty A7-35T, ~/simplyv_ddr), N runs of
#              every test. Raw logs go to <out>/<test>/run_NN.log; campaign_stats.py
#              turns them into tables.
#
#   source ~/simplyv_ddr/settings.sh embedded arty_a7_35t   (and Vivado's settings64.sh)
#   sw/host/campaign_dram.sh [out_dir] [tests]
#
#   tests (default "d1 d2 d5"):
#     d1  program the bitstream (MIG calibrates) + ddr3_test.tcl over JTAG-to-AXI
#     d2  ddr_memtest, mem_lat, ae_opt, ae_opt_ddr (one of each per run; the
#         bitstream is reprogrammed before runs 1, 11, 21)
#     d5  ae_ride over the whole dataset (hop 104, rides restored into DDR3 by GDB)
#   N=<runs> (default 30), START=<first run> (default 1, to resume a campaign),
#   BIT=<bitstream> (default: Stage 1's current build)
set -u
HERE=$(dirname $(realpath $0))
S1=${S1:-$HOME/simplyv_ddr}
N=${N:-30}
START=${START:-1}
OUT=$(realpath -m ${1:-$HERE/../../doc/figures/data/campaign/arty_ddr})
TESTS=${2:-"d1 d2 d5"}
BIT=${BIT:-$S1/hw/xilinx/build/simplyv.runs/impl_1/simplyv.bit}
XIL=$S1/hw/xilinx
BOARDSH=$HERE/board.sh
export EXAMPLES=$S1/sw/SoC/examples

[ "${SIMPLYV_ROOT_DIR:-}" = "$(realpath $S1)" ] || { echo "source $S1/settings.sh first"; exit 1; }
mkdir -p $OUT
echo "$(date -Is) start N=$N START=$START tests=$TESTS bit=$BIT" >> $OUT/campaign.log

program() {
    $BOARDSH program $BIT $(dirname $BIT)/simplyv.ltx > $1 2>&1
    grep -q "End of startup status: HIGH" /tmp/claude_program.log && echo ok || echo FAILED
}

for t in $TESTS; do
case $t in
d1)
    mkdir -p $OUT/d1_ddr3_test
    for i in $(seq -f %02g $START $N); do
        f=$OUT/d1_ddr3_test/run_$i.log
        p=$(program $f.program)
        (cd $XIL && timeout 600 make ddr3_test) > $f 2>&1
        pkill -x hw_server 2>/dev/null || true
        echo "$(date -Is) d1 $i program=$p $(grep -E 'PASS|FAIL' $f | tail -1)" | tee -a $OUT/campaign.log
    done
    ;;
d2)
    for e in ddr_memtest mem_lat ae_opt ae_opt_ddr; do mkdir -p $OUT/$e; done
    for i in $(seq -f %02g $START $N); do
        if [ $(( (10#$i - 1) % 10 )) -eq 0 ]; then
            echo "$(date -Is) d2 $i program=$(program $OUT/program_d2_$i.log)" | tee -a $OUT/campaign.log
        fi
        UNTIL="errors)" $BOARDSH run ddr_memtest $OUT/ddr_memtest/run_$i.log 120 > /dev/null
        for e in mem_lat ae_opt ae_opt_ddr; do
            $BOARDSH run $e $OUT/$e/run_$i.log 180 > /dev/null
        done
        echo "$(date -Is) d2 $i $(for e in ddr_memtest mem_lat ae_opt ae_opt_ddr; do
            echo -n "$e:$(grep -oE 'RESULT: [A-Z]+|memtest (PASS|FAIL)' $OUT/$e/run_$i.log | tail -1 | awk '{print $NF}') "; done)" \
            | tee -a $OUT/campaign.log
    done
    $BOARDSH openocd_stop
    ;;
d5)
    mkdir -p $OUT/ae_ride
    for i in $(seq -f %02g $START $N); do
        if [ $(( (10#$i - 1) % 10 )) -eq 0 ]; then
            echo "$(date -Is) d5 $i program=$(program $OUT/program_d5_$i.log)" | tee -a $OUT/campaign.log
        fi
        # OpenOCD up (board.sh run starts it); the ride needs GDB's restore, so drive it here
        pgrep -x openocd > /dev/null || UNTIL="errors)" $BOARDSH run ddr_memtest $OUT/ae_ride/pre_$i.log 120 > /dev/null
        f=$OUT/ae_ride/run_$i.log
        python3 $HERE/uart_log.py --out $f --until "RESULT:" --timeout 900 &
        ul=$!
        sleep 1
        (cd $EXAMPLES/ae_ride && timeout 900 make run HOP=104) > $f.gdb 2>&1 || true
        wait $ul
        echo "$(date -Is) d5 $i $(grep -oE 'RESULT: [A-Z]+' $f | tail -1)" | tee -a $OUT/campaign.log
    done
    $BOARDSH openocd_stop
    ;;
esac
done
echo "$(date -Is) done" >> $OUT/campaign.log
