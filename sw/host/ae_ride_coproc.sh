#!/bin/bash
# Description: The reference's fault test over whole rides on the co-processor
#              (sw/SoC/examples/ae_ride_coproc): builds the ELF, exports the
#              chunks (once per hop), feeds them through GDB with the UART
#              logged, and compares the board's report with the reference's.
#              Source settings.sh for the board first. OpenOCD must already be
#              listening on GDB_PORT for that board; this script never starts
#              or stops it, so a session on another board is left alone.
#
#   [GDB_PORT=3004] [UART_SCREEN=<session>] sw/host/ae_ride_coproc.sh [hop]
#
#   UART_SCREEN: read the UART through that screen session (one already attached
#   to it) instead of opening the tty, which would steal bytes from the screen.
set -e
hop=${1:-1}
HERE=$(dirname $(realpath $0))
EX=$(realpath $HERE/../SoC/examples/ae_ride_coproc)
RUN=$EX/run_hop$hop
GDB_PORT=${GDB_PORT:-3004}

if ! ss -ltn "sport = :$GDB_PORT" | grep -q LISTEN; then
    echo "nothing listens on port $GDB_PORT: start OpenOCD for the board first" \
         "(make -C hw/xilinx openocd_run GDB_PORT=$GDB_PORT)" >&2
    exit 1
fi
make -C $EX >/dev/null
[ -e $RUN/feed.gdb ] || make -C $EX chunks HOP=$hop
log=$RUN/uart_$(date +%Y%m%d_%H%M%S).log
python3 $HERE/uart_log.py ${UART_SCREEN:+--screen $UART_SCREEN} --out $log --until "RESULT:" --timeout 1800 &
ul=$!
sleep 1
# GDB on the terminal (one line per chunk) and in $log.gdb
if ! make -C $EX run HOP=$hop GDB_PORT=$GDB_PORT 2>&1 | tee $log.gdb | grep --line-buffered -E "^chunk |_exit_wfi|rror|refused"; then
    :
fi
if ! grep -q "_exit_wfi_ok\|_exit_wfi_error" $log.gdb; then
    echo "GDB did not run the program to its end; see $log.gdb" >&2
    kill $ul 2>/dev/null || true
    exit 1
fi
wait $ul || true
python3 $HERE/ae_ride_coproc.py compare --out $RUN --log $log
