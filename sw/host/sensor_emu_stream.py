#!/usr/bin/env python3
"""Stream recorded rides through the Nucleo sensor emulator (sw/stm32_sensemu)
into the SoC's Pmod JB, in real time (the Nucleo's 208 Hz DRDY).

Usage:
    python3 sw/host/sensor_emu_stream.py [--rides fhi:1-10,break:1-10] [--port <tty>]

Order:  start sw/SoC/examples/ae_sensor on the board first (it checks WHO_AM_I
        while the Nucleo is idle), then this script. Keep the FHI rides first:
        ae_sensor takes the first HEALTHY_RIDES as healthy.
Protocol (sw/stm32_sensemu/src/main.c):
  - Nucleo: "READY <ring> <credit> <odr>"; host sends samples while credit lasts,
    <credit> more after each "C" line. Sample: int16 x, y, z, Q2.14, little endian.
  - Sample (0x8000, 0x8000, 0x8000) ends a ride; the Nucleo then reports
    "S <ride> <samples> <reads> <overruns> <underruns>".
"""
import argparse
import glob
import os
import sys
import time

import numpy as np
import serial

SETS = {"fhi": "data/FHI.npz", "break": "data/FHI-BREAK.npz"}
SENTINEL = np.array([[-32768, -32768, -32768]], dtype="<i2")


def parse_rides(spec):
    """'fhi:1-10,break:1-3,break:7' -> [("fhi", 1), ..., ("break", 7)]"""
    out = []
    for part in spec.split(","):
        name, rng = part.split(":")
        if name not in SETS:
            sys.exit("unknown set %r (%s)" % (name, ", ".join(SETS)))
        a, _, b = rng.partition("-")
        out += [(name, n) for n in range(int(a), int(b or a) + 1)]
    return out


def load_rides(ref, rides):
    sys.path.insert(0, ref)
    from lib.fixed_features import to_fixed
    data = {}
    out = []
    for name, n in rides:
        if name not in data:
            data[name] = np.load(os.path.join(ref, SETS[name]))
        raw = to_fixed(data[name]["arr_%d" % (n - 1)]).astype("<i2")   # (T, 3) Q2.14
        if (raw == -32768).all(axis=1).any():
            sys.exit("%s ride %d holds the ride-end sentinel" % (name, n))
        out.append(("%s %d" % (name, n), raw))
    return out


def default_port():
    ports = glob.glob("/dev/serial/by-id/*STLink*")
    if not ports:
        sys.exit("no ST-LINK VCP in /dev/serial/by-id: give --port")
    return ports[0]


def read_line(ser):
    line = ser.readline().decode(errors="replace").strip()
    return line or None


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--rides", default="fhi:1-10,break:1-10")
    ap.add_argument("--ref", default=os.path.expanduser("~/maintenance_prediction"))
    ap.add_argument("--port", default=None)
    ap.add_argument("--baud", type=int, default=115200)
    args = ap.parse_args()

    rides = load_rides(args.ref, parse_rides(args.rides))
    stream = np.concatenate([np.concatenate([r, SENTINEL]) for _, r in rides])
    names = [n for n, _ in rides]
    total = len(stream)

    ser = serial.Serial(args.port or default_port(), args.baud, timeout=0.05)
    ser.reset_input_buffer()

    # The Nucleo says READY while idle (a stream already playing ends first)
    t0 = time.time()
    while True:
        line = read_line(ser)
        if line and line.startswith("READY"):
            _, ring, credit, odr = line.split()
            ring, credit, odr = int(ring), int(credit), int(odr)
            break
        if time.time() - t0 > 30:
            sys.exit("no READY from the Nucleo in 30 s (flashed? idle?)")
    print("%d rides, %d samples, %.0f s at %d Hz (+1 s per ride gap)"
          % (len(rides), total - len(rides), total / odr, odr))

    sent = 0
    allowed = ring - credit                     # one block of margin in the ring
    reports = []
    t_start = time.time()
    while len(reports) < len(rides):
        if sent < total and allowed > sent:
            n = min(allowed, total) - sent
            ser.write(stream[sent:sent + n].tobytes())
            sent += n
        line = read_line(ser)
        if line is None:
            continue
        if line == "C":
            allowed += credit
        elif line.startswith("S "):
            ride, smp, reads, ovr, und = map(int, line.split()[1:])
            name = names[ride - 1] if 0 < ride <= len(names) else "?"
            ok = smp == reads and ovr == 0 and und == 0
            print("%-9s ride %2d: %6d samples, %6d reads, %d overruns, %d underruns  %s  (t=%.0f s)"
                  % (name, ride, smp, reads, ovr, und, "ok" if ok else "CHECK",
                     time.time() - t_start))
            reports.append(ok)
        elif line.startswith("READY") and sent == total and time.time() - t_start > 3:
            break                               # stream over, Nucleo idle again
    good = sum(reports)
    print("%d of %d rides played cleanly (every sample read once by the FPGA)" % (good, len(rides)))
    return 0 if good == len(rides) else 1


if __name__ == "__main__":
    sys.exit(main())
