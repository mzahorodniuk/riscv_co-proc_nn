#!/usr/bin/env python3
"""Log the board's UART with the host's time, for aligning device output with
host events (partial reconfigurations, JTAG traffic).

    python3 sw/host/uart_log.py --out run.log [--dev $XILINX_UART_DEV] \
        [--until 'RESULT:'] [--timeout 600]

Each line is written as "<epoch ms> <line>". Stops when a line contains the
--until text (after --after more lines), after --timeout seconds, or on Ctrl-C.
"""
import argparse
import os
import sys
import time

import serial


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dev", default=os.environ.get("XILINX_UART_DEV") or "/dev/ttyUSB1")
    ap.add_argument("--baud", type=int, default=9600)
    ap.add_argument("--out", required=True)
    ap.add_argument("--until", default=None, help="stop at the first line containing this text")
    ap.add_argument("--after", type=int, default=0, help="lines to keep after --until")
    ap.add_argument("--timeout", type=float, default=600.0)
    args = ap.parse_args()

    port = serial.Serial(args.dev, args.baud, timeout=0.2)
    port.reset_input_buffer()
    t_end = time.time() + args.timeout
    buf = b""
    left = None
    with open(args.out, "w") as f:
        print("[uart_log] %s -> %s" % (args.dev, args.out), file=sys.stderr, flush=True)
        try:
            while time.time() < t_end and left != 0:
                buf += port.read(256)
                while True:
                    # The device ends lines with "\n\r"
                    i = buf.find(b"\n")
                    if i < 0:
                        break
                    line = buf[:i].replace(b"\r", b"").decode("ascii", "replace")
                    buf = buf[i + 1:]
                    f.write("%d %s\n" % (int(time.time() * 1000), line))
                    f.flush()
                    if left is not None:
                        left -= 1
                        if left == 0:
                            break
                    elif args.until and args.until in line:
                        left = args.after if args.after > 0 else 0
                        if left == 0:
                            break
        except KeyboardInterrupt:
            pass
    port.close()


if __name__ == "__main__":
    main()
