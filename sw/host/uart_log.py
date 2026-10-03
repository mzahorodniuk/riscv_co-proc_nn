#!/usr/bin/env python3
"""Log the board's UART with the host's time, for aligning device output with
host events (partial reconfigurations, JTAG traffic).

    python3 sw/host/uart_log.py --out run.log [--dev $XILINX_UART_DEV] \
        [--until 'RESULT:'] [--timeout 600]

Each line is written as "<epoch ms> <line>". Stops when a line contains the
--until text (after --after more lines), after --timeout seconds, or on Ctrl-C.

With --screen <session>, the UART is read through that GNU screen session's
log instead of the device: a screen attached to the UART keeps it, and a second
reader of the tty would steal bytes from it. Logging is switched on in the
session (into <out>.screen) and off again at the end.
"""
import argparse
import os
import subprocess
import sys
import time

import serial


class ScreenLog:
    """The output of a screen session's window, through its log file."""

    def __init__(self, session, path):
        self.session = session
        open(path, "wb").close()
        for cmd in (["logfile", path], ["logfile", "flush", "1"], ["log", "on"]):
            subprocess.run(["screen", "-S", session, "-X"] + cmd, check=True)
        self.f = open(path, "rb")

    def read(self, n):
        data = self.f.read(n)
        if not data:
            time.sleep(0.2)
        return data

    def reset_input_buffer(self):
        self.f.seek(0, os.SEEK_END)

    def close(self):
        subprocess.run(["screen", "-S", self.session, "-X", "log", "off"], check=False)
        self.f.close()


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dev", default=os.environ.get("XILINX_UART_DEV") or "/dev/ttyUSB1")
    ap.add_argument("--baud", type=int, default=9600)
    ap.add_argument("--out", required=True)
    ap.add_argument("--until", default=None, help="stop at the first line containing this text")
    ap.add_argument("--after", type=int, default=0, help="lines to keep after --until")
    ap.add_argument("--timeout", type=float, default=600.0)
    ap.add_argument("--screen", default=None, help="read through this screen session's log")
    args = ap.parse_args()

    if args.screen:
        port = ScreenLog(args.screen, args.out + ".screen")
        args.dev = "screen " + args.screen
    else:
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
