#!/bin/bash
# Description: Board steps for the Stage 2 evaluation, one per call, with the
#              UART captured by uart_log.py (host time on every line).
#              Source settings.sh (and Vivado's settings64.sh) first.
#
#   board.sh program <bitstream> [probes.ltx]   full bitstream (stops OpenOCD first)
#   board.sh run <example> <log> [timeout_s]    OpenOCD up, GDB load + run to
#                                                _exit_wfi_*, UART until RESULT:
#   board.sh start <example> <log> [timeout_s]  load and leave running (gdb_start),
#                                                stop OpenOCD, log UART in the
#                                                background until RESULT: (PID in <log>.pid)
#   board.sh swap <kept build> <dwell_s> <tck_hz> <log> <rm>...
#                                                partials of <kept build> (a, b, c,
#                                                grey), in order (swap_sequence.tcl)
#   board.sh openocd_stop
#
#   UART_SCREEN=<session>: read the UART through that screen session (one that is
#   already attached to it) instead of opening the tty (uart_log.py --screen).
#   EXAMPLES=<dir>: take the programs from another tree (e.g. Stage 1's).
#   UNTIL=<text>: the line that ends a run (default "RESULT:").
set -e
XIL=${SIMPLYV_ROOT_DIR}/hw/xilinx
HERE=$(dirname $(realpath $0))
# Programs come from this script's tree (settings.sh may be another worktree's)
EXAMPLES=${EXAMPLES:-$(realpath $HERE/../SoC/examples)}
UNTIL=${UNTIL:-RESULT:}

openocd_stop() {
    pkill -x openocd 2>/dev/null || true
    for i in $(seq 1 20); do pgrep -x openocd >/dev/null || break; sleep 0.5; done
}

openocd_up() {
    if ! pgrep -x openocd >/dev/null; then
        pkill -x hw_server 2>/dev/null || true
        sleep 1
        (cd $XIL && nohup make openocd_run > /tmp/claude_openocd.log 2>&1 &)
        for i in $(seq 1 180); do
            grep -q "Listening on port 3004" /tmp/claude_openocd.log 2>/dev/null && break
            sleep 0.5
        done
        grep -q "Listening on port 3004" /tmp/claude_openocd.log || { tail -20 /tmp/claude_openocd.log; exit 1; }
    fi
}

case $1 in
program)
    openocd_stop
    pkill -x hw_server 2>/dev/null || true
    sleep 2
    bit=$(realpath $2)
    # probe file: given, next to the bitstream, or at a kept build's root
    ltx=${3:-$(dirname $2)/simplyv.ltx}
    [ -e $ltx ] || ltx=$(dirname $2)/../simplyv.ltx
    ltx=$(realpath $ltx)
    for try in 1 2 3; do
        if (cd $XIL && make program_bitstream XILINX_BITSTREAM=$bit XILINX_PROBE_LTX=$ltx) \
            > /tmp/claude_program.log 2>&1; then break; fi
        echo "program attempt $try failed"; tail -5 /tmp/claude_program.log; sleep 5
    done
    grep -E "End of startup status|ERROR" /tmp/claude_program.log | tail -3
    pkill -x hw_server 2>/dev/null || true
    ;;
run)
    openocd_up
    log=$(realpath -m $3)
    python3 $HERE/uart_log.py ${UART_SCREEN:+--screen $UART_SCREEN} --out $log --until "$UNTIL" --timeout ${4:-300} &
    ul=$!
    sleep 1
    (cd $XIL && timeout ${4:-300} make gdb_run EXAMPLE=$2 ELF_PATH=$EXAMPLES/$2/bin/$2.elf) > $log.gdb 2>&1 || true
    wait $ul
    grep -E "_exit_wfi_ok|_exit_wfi_error" $log.gdb | tail -1
    ;;
start)
    openocd_up
    log=$(realpath -m $3)
    python3 $HERE/uart_log.py ${UART_SCREEN:+--screen $UART_SCREEN} --out $log --until "$UNTIL" --timeout ${4:-600} &
    echo $! > $log.pid
    sleep 1
    (cd $XIL && make gdb_start EXAMPLE=$2 ELF_PATH=$EXAMPLES/$2/bin/$2.elf) > $log.gdb 2>&1
    openocd_stop
    ;;
swap)
    B=$(realpath $2); dwell=$3; tck=$4; log=$(realpath -m $5); shift 5
    parts=""
    for rm in "$@"; do
        case $rm in
            grey) p=$(ls $B/impl_grey/*greybox_partial.bit) ;;
            *)    p=$(ls $B/impl_*/*_rm_${rm}_partial.bit) ;;
        esac
        parts="$parts $p"
    done
    openocd_stop
    (cd $XIL && make swap_sequence XILINX_BITSTREAM=$B/impl_1/simplyv.bit XILINX_PROBE_LTX=$B/simplyv.ltx \
        NN_DWELL=$dwell NN_TCK=$tck NN_SWAPS="$parts") > $log.vivado 2>&1 || true
    grep "^\[SWAP\]" $log.vivado > $log
    pkill -x hw_server 2>/dev/null || true
    cat $log
    ;;
openocd_stop)
    openocd_stop
    ;;
esac
