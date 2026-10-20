#!/usr/bin/env python3
"""Stream whole rides into the sensor emulator over Ethernet and have
sw/SoC/examples/ae_stream_cpu score them on the board: the core reads every
sample through the AXI Quad SPI on its DRDY interrupt and has the co-processor
score each window.

    python3 sw/host/sens_feed.py --run <export dir> [--elf ae_stream_cpu.elf]
        [--sets FHI,FHI-BREAK] [--rides 1-10] [--rate 416] [--out uart.log]

The rides are those of an `ae_ride_coproc.py export` (int16 Q2.14 samples of
FHI / FHI-BREAK rides 1-10, cut into chunks of whole windows at one hop):
the chunks are joined back into each ride's samples (up to the end of its last
window), and reference.npz gives each ride's integer window scores, so the
board checks its sum (and a position-weighted sum) bit for bit, as
ae_ride_coproc does per chunk.

Per ride: the ride is described in the program's stream_ctl (symbol from the
ELF), the board restarts the stream, and the samples go into the emulator's
FIFO through its push window, kept between the low and high marks; the
emulator then releases them at --rate samples per second, as a sensor would.
The UART goes to --out; at the end the report is compared with the references
(ae_ride_coproc.py compare) when every ride was streamed.

Needs the bitstream with the sensor emulator (SENS_EMU) and the management
controller; nothing over USB.
"""
import argparse
import os
import re
import subprocess
import sys
import time

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import netboard  # noqa: E402

ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
ELF = os.path.join(ROOT, "sw", "SoC", "examples", "ae_stream_cpu", "bin", "ae_stream_cpu.elf")

EMU = 0x70000                     # SENSEMU_0 (hw/xilinx/rtl/sens/sens_emu_regs.sv)
EMU_LEVEL = EMU + 0x88
EMU_WINDOW = EMU + 0x800
FIFO = 512
LOW, PUSH_MAX = 256, 256          # top up below LOW, at most PUSH_MAX samples (2 KiB) at once
CLK_HZ = 20_000_000
WINDOW = 208
SETS = {"FHI": 0, "FHI-BREAK": 1}
ST_READY = 0x52454459
CMD_RIDE, CMD_END = 1, 2

# stream_ctl_t (main.c), word offsets
F = {k: 4 * i for i, k in enumerate(
    ("state", "cmd", "seq", "set", "ride", "n_samples", "hop", "exp_sum", "exp_wsum", "check",
     "emu_period", "armed", "done"))}


def load_rides(run):
    """{(set, ride): (samples int16[n, 3], hop, check)} from feed.gdb + chunks."""
    gdb = open(os.path.join(run, "feed.gdb")).read().splitlines()
    rides, hop, check = {}, None, None
    for k, line in enumerate(gdb):
        m = re.match(r"# chunk (\d+): (\S+) ride (\d+), windows \d+-\d+, samples (\d+)-(\d+)", line)
        if m:
            c, s, n, lo = int(m.group(1)), SETS[m.group(2)], int(m.group(3)), int(m.group(4))
            q = np.fromfile(os.path.join(run, "chunks", "c%04d.bin" % c), dtype="<i2").reshape(-1, 3)
            have = rides.get((s, n))
            if have is None:
                assert lo == 0
                rides[(s, n)] = q
            else:
                # chunks overlap by up to a window: the overlap must agree
                assert lo <= len(have) and np.array_equal(have[lo:], q[:len(have) - lo])
                rides[(s, n)] = np.concatenate([have, q[len(have) - lo:]])
        m = re.match(r"set var ride_ctl\.(hop|check) = (\d+)u", line)
        if m:
            if m.group(1) == "hop":
                hop = int(m.group(2))
            else:
                check = int(m.group(2))
    return rides, hop, check


def expected(run, n_rides):
    """Per ride (in export order) the integer scores' sum and weighted sum."""
    z = np.load(os.path.join(run, "reference.npz"), allow_pickle=True)
    out = []
    for sc in z["iscores"]:
        sc = np.asarray(sc, dtype=np.int64)
        out.append((int(sc.sum()) & 0xFFFFFFFF,
                    int((sc * np.arange(1, len(sc) + 1)).sum()) & 0xFFFFFFFF, len(sc)))
    assert len(out) == n_rides
    return out


def parse_rides(spec):
    if "-" in spec:
        a, b = spec.split("-")
        return list(range(int(a), int(b) + 1))
    return [int(x) for x in spec.split(",")]


class Board:
    def __init__(self, m, base):
        self.m, self.base = m, base

    def get(self, k):
        return self.m.peek(self.base + F[k])

    def put(self, k, v):
        self.m.poke(self.base + F[k], v)

    def wait(self, k, v, u, timeout=30.0, what=""):
        t0 = time.time()
        while self.get(k) != v:
            u.poll()
            if time.time() - t0 > timeout:
                raise netboard.MgmtError("board did not reach %s = %#x (%s)" % (k, v, what))


def stream(m, u, q, rate_hz):
    """Push the samples, keeping the FIFO topped up. Returns the lowest level
    seen after the first top-up (0 means the emulator may have waited)."""
    words = np.empty((len(q), 2), dtype="<u4")
    xyz = q.astype("<u2").astype("<u4")
    words[:, 0] = xyz[:, 0] | (xyz[:, 1] << 16)
    words[:, 1] = xyz[:, 2]
    data = words.tobytes()
    sent, low_seen, period = 0, FIFO, 1.0 / rate_hz
    while sent < len(q):
        lv = m.peek(EMU_LEVEL)
        if lv & 0x80000000:
            raise netboard.MgmtError("emulator FIFO overflow (a push found it full)")
        level = lv & 0x3FF
        if sent:
            low_seen = min(low_seen, level)
        if level < LOW:
            k = min(FIFO - level, PUSH_MAX, len(q) - sent)
            m.write(EMU_WINDOW, data[8 * sent:8 * (sent + k)])
            sent += k
        else:
            u.poll()
            time.sleep(min(0.2, (level - LOW + 1) * period / 2))
    return low_seen


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--host", default=netboard.HOST)
    ap.add_argument("--run", required=True, help="ae_ride_coproc.py export directory")
    ap.add_argument("--elf", default=ELF)
    ap.add_argument("--sets", default="FHI,FHI-BREAK")
    ap.add_argument("--rides", default="1-10")
    ap.add_argument("--rate", type=float, default=416.0, help="samples per second")
    ap.add_argument("--out", help="UART log (default <run>/stream_<time>.log)")
    a = ap.parse_args()

    run = os.path.abspath(a.run)
    rides, hop, check = load_rides(run)
    exp = expected(run, len(rides))
    order = sorted(rides)                      # export order: set, then ride
    want = [(SETS[s], n) for s in a.sets.split(",") for n in parse_rides(a.rides)]
    period = int(round(CLK_HZ / a.rate))
    out = a.out or os.path.join(run, "stream_%s.log" % time.strftime("%Y%m%d_%H%M%S"))
    total = sum(len(rides[k]) for k in want)
    print("[FEED] %d rides, %d samples at %.0f Hz (period %d cycles): %.0f s; hop %d, check %d; log %s"
          % (len(want), total, CLK_HZ / period, period, total * period / CLK_HZ, hop, check, out),
          file=sys.stderr)

    m = netboard.Mgmt(a.host)
    syms = netboard.load(m, a.elf)
    b = Board(m, syms["stream_ctl"])
    m.poke(b.base + F["state"], 0)
    u = netboard.UartLog(a.host, out)
    m.set_bits(netboard.CTRL_CORE_HOLD, False)
    status = 1
    try:
        b.wait("state", ST_READY, u, what="program start")
        t_start = time.time()
        for seq, key in enumerate(want, 1):
            q = rides[key]
            es, ew, nw = exp[order.index(key)]
            assert nw == (len(q) - WINDOW) // hop + 1
            for k, v in (("seq", seq), ("set", key[0]), ("ride", key[1]), ("n_samples", len(q)),
                         ("hop", hop), ("exp_sum", es), ("exp_wsum", ew), ("check", check),
                         ("emu_period", period), ("cmd", CMD_RIDE)):
                b.put(k, v)
            b.wait("armed", seq, u, what="ride %d armed" % seq)
            t0 = time.time()
            low = stream(m, u, q, CLK_HZ / period)
            b.wait("done", seq, u, timeout=10 + 2 * FIFO * period / CLK_HZ + len(q) * period / CLK_HZ,
                   what="ride %d done" % seq)
            print("[FEED] ride %d/%d (%s %d): %d samples in %.1f s, FIFO low %d"
                  % (seq, len(want), "FHI" if key[0] == 0 else "FHI-BREAK", key[1], len(q),
                     time.time() - t0, low), file=sys.stderr)
        b.put("cmd", CMD_END)
        # the report is printed at 9600 baud: wait for _exit_code up to 15 s
        code, t_end = None, time.time() + 15
        while time.time() < t_end:
            u.poll()
            code = m.peek(syms["_exit_code"])
            if code != 0xffffffff:
                break
            time.sleep(0.05)
        for _ in range(10):
            u.poll()
        print("[FEED] exit %s after %.0f s" % (code, time.time() - t_start), file=sys.stderr)
        status = 0 if code == 0 else 1
    finally:
        u.close()
        m.close()
    if len(want) == len(rides):
        r = subprocess.call([sys.executable, os.path.join(HERE, "ae_ride_coproc.py"), "compare",
                             "--out", run, "--log", out])
        status = status or r
    return status


if __name__ == "__main__":
    sys.exit(main())
