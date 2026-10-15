#!/usr/bin/env python3
"""Reference for the sensor DMA testbench (step 17).

  gen   --n N [--seed S] --out samples.hex
        N random 3-axis int16 samples (edge values first), one per line as
        12 hex digits {z, y, x} for $readmemh.
  check --samples samples.hex --out out.txt --n N --len L --win W --hop H
        [--mirror 0|1]
        The bench's NNMEM image against the DMA's packing done here (sample i
        at byte 6i of the even ring, x y z little-endian; with the mirror also
        at (i - 1) mod L of the odd ring), and its window log and counters
        against the expected windows.
"""
import argparse
import random
import sys

NN_BASE = 0x50000
NN_SIZE = 0x8000
ODD_BASE = NN_BASE + 0x3000
MISS_FROM = 10     # tb_sdma.sv: windows MISS_FROM .. MISS_FROM+2 left pending


def gen(args):
    rnd = random.Random(args.seed)
    edge = [-32768, 32767, 0, -1, 1, 16384, -16384]
    with open(args.out, "w") as f:
        for i in range(args.n):
            if i < len(edge) ** 2:
                x, y, z = edge[i % 7], edge[(i // 7) % 7], edge[(i * 3) % 7]
            else:
                x, y, z = (rnd.randint(-32768, 32767) for _ in range(3))
            f.write("%04x%04x%04x\n" % (z & 0xFFFF, y & 0xFFFF, x & 0xFFFF))


def read_samples(path, n):
    out = []
    with open(path) as f:
        for line in f:
            v = int(line, 16)
            out.append((v & 0xFFFF, (v >> 16) & 0xFFFF, (v >> 32) & 0xFFFF))
            if len(out) == n:
                break
    return out


def image(samples, ring_len, mirror):
    mem = bytearray([0xEE]) * NN_SIZE

    def put(addr, s):
        off = addr - NN_BASE
        mem[off:off + 6] = b"".join(v.to_bytes(2, "little") for v in s)

    for i, s in enumerate(samples):
        j = i % ring_len
        put(NN_BASE + 6 * j, s)
        if mirror:
            put(ODD_BASE + 6 * ((j - 1) % ring_len), s)
    return mem


def check(args):
    samples = read_samples(args.samples, args.n)
    exp_mem = image(samples, args.len, args.mirror)
    n_win = (args.n - args.win) // args.hop + 1 if args.n >= args.win else 0
    exp_wins = [(c, (c - 1) * args.hop, ((c - 1) * args.hop) % args.len)
                for c in range(1, n_win + 1)
                if not MISS_FROM <= c < MISS_FROM + 3]
    exp_cnt = {"SAMPLE_CNT": args.n, "WIN_CNT": n_win,
               "MISSED": 3 if n_win >= MISS_FROM + 3 else None, "STATUS": 0}

    wins, cnt, mem = [], {}, bytearray(NN_SIZE)
    with open(args.out) as f:
        for line in f:
            t = line.split()
            if t[0] == "WIN":
                wins.append(tuple(int(v) for v in t[1:4]))
            elif t[0] == "MEM":
                off = int(t[1], 16) - NN_BASE
                mem[off:off + 16] = bytes(int(v, 16) for v in t[2:])
            else:
                cnt[t[0]] = int(t[1])

    errors = 0
    for k, v in exp_cnt.items():
        if v is not None and cnt.get(k) != v:
            print("FAIL: %s %s, expected %d" % (k, cnt.get(k), v))
            errors += 1
    if wins != exp_wins:
        bad = next((i for i, (a, b) in enumerate(zip(wins, exp_wins)) if a != b),
                   min(len(wins), len(exp_wins)))
        print("FAIL: window log differs at entry %d: %s, expected %s (%d logged, %d expected)" % (
            bad, wins[bad] if bad < len(wins) else None,
            exp_wins[bad] if bad < len(exp_wins) else None, len(wins), len(exp_wins)))
        errors += 1
    diff = [i for i in range(NN_SIZE) if mem[i] != exp_mem[i]]
    if diff:
        print("FAIL: NNMEM image: %d bytes differ, first at 0x%05x (got %02x, expected %02x)" % (
            len(diff), NN_BASE + diff[0], mem[diff[0]], exp_mem[diff[0]]))
        errors += 1
    print("check: %d samples, %d windows (%d served), image %d B byte-exact%s" % (
        args.n, n_win, len(wins), NN_SIZE, "" if not diff else " NO"))
    print("CHECK: PASS" if errors == 0 else "CHECK: FAIL (%d)" % errors)
    return errors == 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    g = sub.add_parser("gen")
    g.add_argument("--n", type=int, required=True)
    g.add_argument("--seed", type=int, default=1)
    g.add_argument("--out", required=True)
    c = sub.add_parser("check")
    c.add_argument("--samples", required=True)
    c.add_argument("--out", required=True)
    for k in ("n", "len", "win", "hop"):
        c.add_argument("--" + k, type=int, required=True)
    c.add_argument("--mirror", type=int, default=0)
    args = ap.parse_args()
    if args.cmd == "gen":
        gen(args)
    else:
        sys.exit(0 if check(args) else 1)


if __name__ == "__main__":
    main()
