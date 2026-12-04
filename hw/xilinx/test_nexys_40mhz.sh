#!/bin/bash
# Board tests of the 40 MHz build (build_nexys_40mhz, MGMT_LITEETH DFX):
# program, Ethernet checks, RM swaps, ae_bench campaign (RM Q and F, N runs),
# ae_sensor with the STM32 on JB (RM Q/F x hop 104/1), ae_ride over JTAG.
# Logs: build_nexys_40mhz/board_tests/; summary.log has one line per step.
# Env: N (campaign runs, 10), SKIP="campaign sensor ride" to leave steps out,
#      B (runs directory) and O (log directory) to test another build.
R="$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd)"
cd $R
source /tools/Xilinx/Vivado/2024.2/settings64.sh >/dev/null
export PATH=/opt/riscv32/bin:$PATH
SIMPLYV_MAIN_CLOCK=MBUS_40 source settings.sh embedded >/dev/null
B=${B:-$R/hw/xilinx/build_nexys_40mhz/simplyv.runs}
O=${O:-$R/hw/xilinx/build_nexys_40mhz/board_tests}
mkdir -p $O
E="python3 $R/sw/host/board_liteeth.py"
EX=$R/sw/SoC/examples
N=${N:-10}
PQ=$(ls $B/impl_1/*_rm_q_partial.bit); PF=$(ls $B/impl_f/*_rm_f_partial.bit)
step() { echo "=== $(date -Is) $*" | tee -a $O/summary.log; }
skip() { [[ " $SKIP " == *" $1 "* ]]; }
res()  { grep -aoE 'RESULT: [A-Z]+' $1 2>/dev/null | tail -1; }

step "program $B/impl_1/simplyv.bit"
sw/host/board_jtag.sh openocd_stop > /dev/null 2>&1
sw/host/board_jtag.sh program $B/impl_1/simplyv.bit > $O/program.log 2>&1
step "program: $(grep -o 'End of startup status: [A-Z]*' $O/program.log | tail -1)"
for i in $(seq 60); do ping -c1 -W1 192.168.50.20 > /dev/null 2>&1 && break; sleep 1; done
ping -c 10 192.168.50.20 > $O/ping.log 2>&1
step "ping: $(grep -E 'packet loss|rtt' $O/ping.log | tr '\n' ' ')"
$E info > $O/info.log 2>&1;  step "info: $(tr '\n' ' ' < $O/info.log | cut -c1-300)"
$E icapreg 0x0C > $O/icap.log 2>&1; step "icapreg 0x0C: $(tail -1 $O/icap.log)"
$E rm > $O/rm.log 2>&1; step "rm: $(tail -1 $O/rm.log)"
timeout 120 $E run $EX/hello_world/bin/hello_world.elf --out $O/hello.log --timeout 20 > /dev/null 2>&1
step "hello_world: $(grep -a -m1 'Hello' $O/hello.log)"
$E speed 4 > $O/speed.log 2>&1; step "speed: $(tail -1 $O/speed.log)"
for p in $PF $PQ; do
    t0=$(date +%s.%N); $E swap $p > $O/swap_$(basename $p .bit).log 2>&1; t1=$(date +%s.%N)
    step "swap $(basename $p): $(tail -1 $O/swap_$(basename $p .bit).log), $(echo "$t1 - $t0" | bc) s, rm $($E rm 2>&1 | tail -1)"
done

if ! skip campaign; then
    step "campaign_speedup N=$N (RM q f)"
    NET="$E" N=$N sw/host/campaign_speedup.sh cv32e40p $B $O/campaign q f > $O/campaign.out 2>&1
    python3 sw/host/campaign_speedup_report.py $O/campaign --mhz 40 --md $O/campaign/report.md \
        --csv $O/campaign/report.csv > $O/campaign_report.out 2>&1
    step "campaign: $(grep -c 'PASS' $O/campaign/campaign.log) lines with PASS, \
$(grep -cE ':(FAIL|ERROR|)( |$)' $O/campaign/campaign.log) lines with a non-PASS; report $O/campaign/report.md"
fi

if ! skip sensor; then
    for rm in q f; do
        [ $rm = q ] && p=$PQ || p=$PF
        $E swap $p > /dev/null 2>&1
        for hop in 104 1; do
            make -C $EX/ae_sensor clean > /dev/null; make -C $EX/ae_sensor HOP=$hop > /dev/null 2>&1
            L=$O/ae_sensor_${rm}_hop${hop}
            step "ae_sensor RM $rm hop $hop (rm id $($E rm 2>&1 | tail -1))"
            timeout 1800 $E run $EX/ae_sensor/bin/ae_sensor.elf --out $L.log --timeout 1700 > $L.run 2>&1 &
            up=$!
            sleep 8
            timeout 1700 python3 sw/host/sensor_emu_stream.py > $L.stream 2>&1
            wait $up
            step "ae_sensor RM $rm hop $hop: $(res $L.log); $(grep -aiE 'load|overrun|rides' $L.log | tail -3 | tr '\n' ' ')"
        done
    done
    $E swap $PQ > /dev/null 2>&1
fi

if ! skip ride; then
    step "ae_ride hop 104 over JTAG (RM $($E rm 2>&1 | tail -1))"
    (setsid make -C hw/xilinx openocd_run > $O/openocd.log 2>&1 &)
    for i in $(seq 60); do grep -q "Listening on port 3004" $O/openocd.log && break; sleep 1; done
    FEAT=hls BACKEND=apu timeout 3600 sw/host/ae_ride_run.sh 104 > $O/ae_ride.log 2>&1
    step "ae_ride: exit $?; $(tail -4 $O/ae_ride.log | tr '\n' ' ')"
    sw/host/board_jtag.sh openocd_stop > /dev/null 2>&1
fi
step "done"
echo done > $O/DONE
