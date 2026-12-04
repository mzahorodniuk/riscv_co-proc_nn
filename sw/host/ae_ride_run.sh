#!/bin/bash
# Description: Run the whole-ride fault test on the board (sw/SoC/examples/ae_ride):
#              build, make the chunks, feed them through GDB, compare with the reference.
#
# Usage:
#   [FEAT=hls|cpu] [BACKEND=apu|axi] [GDB_PORT=3004] [UART_SCREEN=<session>] \
#       sw/host/ae_ride_run.sh [hop]
#
# Env:   UART_SCREEN  read the UART through that screen session instead of the tty
# Needs: settings.sh sourced; OpenOCD already listening on GDB_PORT
#        (this script never starts or stops it).
set -e
hop=${1:-1}
HERE=$(dirname $(realpath $0))
EX=$(realpath $HERE/../SoC/examples/ae_ride)
RUN=$EX/run_hop$hop
GDB_PORT=${GDB_PORT:-3004}
FLAGS="FEAT=${FEAT:-hls} BACKEND=${BACKEND:-apu}"

if ! ss -ltn "sport = :$GDB_PORT" | grep -q LISTEN; then
    echo "nothing listens on port $GDB_PORT: start OpenOCD for the board first" \
         "(make -C hw/xilinx openocd_run GDB_PORT=$GDB_PORT)" >&2
    exit 1
fi
make -C $EX $FLAGS >/dev/null
[ -e $RUN/feed.gdb ] || make -C $EX chunks HOP=$hop
log=$RUN/uart_${FEAT:-hls}_${BACKEND:-apu}_$(date +%Y%m%d_%H%M%S).log
python3 $HERE/uart_log.py ${UART_SCREEN:+--screen $UART_SCREEN} --out $log --until "RESULT:" --timeout 1800 &
ul=$!
sleep 1
# GDB on the terminal (one line per chunk) and in $log.gdb
if ! make -C $EX run HOP=$hop GDB_PORT=$GDB_PORT $FLAGS 2>&1 | tee $log.gdb | grep --line-buffered -E "^chunk |_exit_wfi|rror|refused"; then
    :
fi
if ! grep -q "_exit_wfi_ok\|_exit_wfi_error" $log.gdb; then
    echo "GDB did not run the program to its end; see $log.gdb" >&2
    kill $ul 2>/dev/null || true
    exit 1
fi
wait $ul || true
python3 $HERE/ae_ride_ref.py compare --out $RUN --log $log
