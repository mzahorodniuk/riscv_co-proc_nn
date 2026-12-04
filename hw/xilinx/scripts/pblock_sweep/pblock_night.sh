#!/bin/bash
# Description: Pblock position/size sweep, unattended. Reuses the synthesis of
#              a kept DFX project (BASE, a copy of build_nexys_40mhz) and
#              re-implements it per floorplan variant (pblock_impl.tcl), then
#              board-tests the variants that met timing and passed pr_verify.
#              One line per step in status.log.
# Env: DEADLINE (epoch s, default 09:00 today), RUN_EST (s per run, 4500),
#      N (campaign runs, 5), SWAPS (10), VIVADO_JOBS (3)
R="$(cd "$(dirname "$(readlink -f "$0")")/../../../.." && pwd)"
X=$R/hw/xilinx
P=$X/scripts/pblock_sweep
C=$X/synth/constraints
S=$X/build_pblock_sweep
BASE=$X/build_pblock_base
DEADLINE=${DEADLINE:-$(date -d 'today 09:00' +%s)}
RUN_EST=${RUN_EST:-4500}
N=${N:-5}
SWAPS=${SWAPS:-10}
export VIVADO_JOBS=${VIVADO_JOBS:-3}
cd $R
source /tools/Xilinx/Vivado/2024.2/settings64.sh >/dev/null
export PATH=/opt/riscv32/bin:$PATH
SIMPLYV_MAIN_CLOCK=MBUS_40 source settings.sh embedded >/dev/null
mkdir -p $S/runs
log() { echo "$(date -Is) $*" | tee -a $S/status.log; }
kv()  { grep -m1 "^$2=" $1 2>/dev/null | cut -d= -f2-; }
E="python3 $R/sw/host/board_liteeth.py"
BOARD_IP=192.168.50.20

# A restarted driver waits for an implementation still running from the last one
while pgrep -f "pblock_impl.tcl" > /dev/null; do sleep 30; done
log "start; deadline $(date -d @$DEADLINE -Is); base $BASE; jobs $VIVADO_JOBS"
{ echo "head $(git rev-parse HEAD)"; echo "branch $(git rev-parse --abbrev-ref HEAD)";
  echo "diff sha1 $(git diff | sha1sum | cut -c1-40)"; echo "base synth from build_nexys_40mhz ($(stat -c %y $BASE/simplyv.runs/synth_1/simplyv.dcp))"; } > $S/tree.txt

# One implementation: name variant probe(-|file) directive(-|name)
impl() {
    local name=$1 variant=$2 probe=$3 dir=$4 budget=25.0
    local out=$S/runs/$name
    [ "$probe" != "-" ] && budget=22.222
    if [ -f $out/result.txt ] && grep -q '^done=1' $out/result.txt; then log "$name: already done"; return; fi
    local now=$(date +%s)
    if (( now + RUN_EST + ${RESERVE:-0} > DEADLINE )); then log "$name: SKIPPED (deadline)"; return; fi
    for attempt in 1 2; do
        rm -rf $out; mkdir -p $out
        log "$name: start (variant $variant, probe $probe, directive $dir, attempt $attempt)"
        local pf=-; [ "$probe" != "-" ] && pf=$C/$probe
        local t0=$(date +%s)
        (cd $out && timeout 9000 vivado -mode batch -nojournal -log vivado.txt -source $P/pblock_impl.tcl \
            -tclargs $BASE/simplyv.xpr $C/nn_rp_pblock_xc7a100t_$variant.xdc $pf $dir $budget $out > console.txt 2>&1)
        local rc=$?
        echo "vivado_rc=$rc" >> $out/result.txt
        # Retry once only if Vivado itself died early (crash, not a timeout)
        # before the runs reported a status
        if grep -q '^status_impl_1=' $out/result.txt; then break; fi
        log "$name: Vivado exit $rc without run status after $(( $(date +%s) - t0 )) s"
        if [ $rc = 124 ] || (( $(date +%s) - t0 > 600 )); then break; fi
    done
    local r=$out/result.txt
    log "$name: done rc=$(kv $r vivado_rc) impl_1=$(kv $r status_impl_1) impl_f=$(kv $r status_impl_f) impl_grey=$(kv $r status_impl_grey) pr_verify=$(kv $r pr_verify) synth_rerun=$(kv $r synth_rerun) WNS q/f/grey=$(kv $out/impl_1/metrics.txt wns)/$(kv $out/impl_f/metrics.txt wns)/$(kv $out/impl_grey/metrics.txt wns) wall=$(kv $r impl_wall_s)s"
}

# Timing met and pr_verify passed in every configuration
good() {
    local out=$S/runs/$1
    [ "$(kv $out/result.txt pr_verify)" = PASS ] || return 1
    for r in impl_1 impl_f impl_grey; do
        local w=$(kv $out/$r/metrics.txt wns)
        [ -n "$w" ] && [ "$w" != NA ] || return 1
        awk -v w=$w 'BEGIN{exit !(w >= 0)}' || return 1
        [ -f $out/$r/simplyv.bit ] || return 1
    done
}

board_up() {
    ping -c2 -W1 $BOARD_IP > /dev/null 2>&1 && return 0
    log "board: no ping, re-programming build_nexys_40mhz"
    sw/host/board_jtag.sh openocd_stop > /dev/null 2>&1
    sw/host/board_jtag.sh program $X/build_nexys_40mhz/simplyv.runs/impl_1/simplyv.bit > $S/reprogram.txt 2>&1
    sleep 60
    ping -c2 -W1 $BOARD_IP > /dev/null 2>&1
}

board() {
    local name=$1 out=$S/runs/$1
    if ! good $name; then log "$name board: SKIPPED (timing or pr_verify not met)"; return; fi
    if ! board_up; then log "$name board: SKIPPED (board does not answer)"; BOARD_DOWN=1; return; fi
    log "$name board: start"
    rm -rf $out/board; mkdir -p $out/board
    B=$out O=$out/board N=$N SKIP="sensor ride" timeout 2400 $X/test_nexys_40mhz.sh > $out/board/test.txt 2>&1
    log "$name board: test exit $?"
    # Timed swaps: alternate F and Q, ICAP time as the board reports it
    local pq=$(ls $out/impl_1/*_rm_q_partial.bit) pf=$(ls $out/impl_f/*_rm_f_partial.bit)
    : > $out/board/swaps.txt
    for i in $(seq $SWAPS); do
        for p in $pf $pq; do
            t0=$(date +%s.%N); l=$(timeout 60 $E swap $p 2>&1 | tail -1); t1=$(date +%s.%N)
            echo "$(basename $p) host_s=$(echo "$t1 - $t0" | bc) $l" >> $out/board/swaps.txt
        done
    done
    log "$name board: $(grep -c 'RESULT\|PASS' $out/board/campaign/campaign.log 2>/dev/null) campaign PASS lines; swaps $(grep -c 'ms' $out/board/swaps.txt)"
}

# 1. Every variant at 40 MHz, most informative first
V40="wide tight2 tall4 hi3 low narrow3"
for v in $V40; do impl ${v}_40 $v - -; done

# 2. Board tests of the 40 MHz variants
BOARD_DOWN=0
for v in $V40; do
    [ $BOARD_DOWN = 1 ] && { log "${v}_40 board: SKIPPED (board down)"; continue; }
    board ${v}_40
done

# 3. Fmax probes at 45 MHz and tool-variation runs, while time allows (keep 10 min to collect)
RESERVE=600
impl wide_45    wide    fmax_mbus40_45mhz.xdc -
impl tight2_45  tight2  fmax_mbus40_45mhz.xdc -
impl wide_40_explore wide - Explore
impl tall4_45   tall4   fmax_mbus40_45mhz.xdc -
impl hi3_45     hi3     fmax_mbus40_45mhz.xdc -
impl low_45     low     fmax_mbus40_45mhz.xdc -
impl wide_40_extranet wide - ExtraNetDelay_high
impl narrow3_45 narrow3 fmax_mbus40_45mhz.xdc -

# Board back on the deployed build
if [ $BOARD_DOWN = 0 ]; then
    sw/host/board_jtag.sh openocd_stop > /dev/null 2>&1
    sw/host/board_jtag.sh program $X/build_nexys_40mhz/simplyv.runs/impl_1/simplyv.bit > $S/program_back.txt 2>&1
    log "board back on build_nexys_40mhz: $(grep -o 'End of startup status: [A-Z]*' $S/program_back.txt | tail -1)"
fi
python3 $P/pblock_collect.py $S $R/doc/figures/data/pblock_sweep > $S/collect.txt 2>&1
log "collect exit $?"
log "end"
echo done > $S/NIGHT_DONE
