#!/usr/bin/env python3
"""Whole rides on the co-processor (sw/SoC/examples/ae_ride): the reference's fault test.

    ~/maintenance_prediction/.venv/bin/python sw/host/ae_ride.py export --hop 1 --out <dir>
    python3 sw/host/ae_ride.py compare --out <dir> --log <uart log>

export   score every window of FHI / FHI-BREAK rides 1-10 as the reference does and
         cut each ride into chunks that fit NNMEM. Writes chunks/*.bin, feed.gdb,
         reference.txt, reference.npz into <dir>.
compare  the board's report (board_uart.py log) next to the reference's.
"""

import argparse
import os
import re
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))

WINDOW = 208
NNMEM_BASE = 0x50000
NNMEM_BYTES = 0x8000
SAMPLE_BYTES = 6
SETS = [(0, "FHI", "data/FHI.npz"), (1, "FHI-BREAK", "data/FHI-BREAK.npz")]
RIDES = 10


def max_samples(hop):
    return NNMEM_BYTES // 2 // SAMPLE_BYTES if hop % 2 else NNMEM_BYTES // SAMPLE_BYTES


def export(args):
    out = os.path.abspath(args.out)
    os.makedirs(os.path.join(out, "chunks"), exist_ok=True)

    os.chdir(args.ref)
    sys.path.insert(0, args.ref)
    import torch
    from lib.model import DAEParam
    from lib.utils import (get_indexed_sample_from_data, get_window_slices_from_sample,
                           get_slice_params, load_model)
    from lib.fixed_features import to_fixed

    model = load_model(DAEParam(21), args.model)

    st = os.stat(args.model)
    model_id = "%s %d %d" % (os.path.abspath(args.model), st.st_size, st.st_mtime_ns)
    cache = os.path.join(out, "reference.npz")
    if os.path.exists(cache) and int(np.load(cache)["hop"]) == args.hop \
            and str(np.load(cache)["model"]) == model_id:
        print("reference from %s" % cache)
        ferr = list(np.load(cache, allow_pickle=True)["ferr"])
    else:
        ferr = []
        for s, name, npz in SETS:
            for n in range(1, RIDES + 1):
                raw = get_indexed_sample_from_data(npz, n)
                wins = get_window_slices_from_sample(raw, WINDOW, args.hop)
                x = torch.tensor(np.stack([get_slice_params(w) for w in wins]), dtype=torch.float32)
                with torch.no_grad():
                    # per window, as get_sample_error() accumulates .item()s
                    ferr.append((model(x) - x).abs().sum(1).double().numpy())
                print("%s ride %2d: %6d samples, %6d windows" % (name, n, len(raw), len(wins)))
        np.savez(cache, hop=args.hop, model=model_id, ferr=np.array(ferr, dtype=object))

    # Chunks and the GDB feed
    wmax = (max_samples(args.hop) - WINDOW) // args.hop + 1
    gdb = ["b ride_wait_chunk", "b _exit_wfi_ok", "b _exit_wfi_error", "c"]
    n_chunks, i = 0, 0
    for s, name, npz in SETS:
        for n in range(1, RIDES + 1):
            q = to_fixed(get_indexed_sample_from_data(npz, n)).astype("<i2")
            nw = len(ferr[i])
            i += 1
            for a in range(0, nw, wmax):
                b = min(a + wmax, nw)
                lo, hi = a * args.hop, (b - 1) * args.hop + WINDOW
                path = os.path.join(out, "chunks", "c%04d.bin" % n_chunks)
                with open(path, "wb") as f:
                    f.write(q[lo:hi].tobytes())
                gdb += ["# chunk %d: %s ride %d, windows %d-%d, samples %d-%d"
                        % (n_chunks, name, n, a, b - 1, lo, hi - 1),
                        "echo chunk %d/@N@: %s ride %d\\n" % (n_chunks + 1, name, n),
                        "restore %s binary 0x%x" % (path, NNMEM_BASE)]
                for k, v in (("set", s), ("ride", n), ("last", int(b == nw)), ("hop", args.hop),
                             ("n_samples", hi - lo), ("n_windows", b - a), ("cmd", 1)):
                    gdb.append("set var ride_ctl.%s = %du" % (k, v))
                gdb.append("c")
                n_chunks += 1
    gdb += ["# end of the run", "set var ride_ctl.cmd = 0u", "c"]
    with open(os.path.join(out, "feed.gdb"), "w") as f:
        f.write("\n".join(gdb).replace("@N@", str(n_chunks)) + "\n")

    # main.py's report
    lines, i = ["# float, as main.py (reference)"], 0
    for s, name, npz in SETS:
        lines.append("Test %s" % name)
        for n in range(1, RIDES + 1):
            e = sum(ferr[i].tolist()) / len(ferr[i])
            lines += ["%d Average window error: %f" % (n, e), "Average window score: %f" % (100 / (1 + e))]
            i += 1
    with open(os.path.join(out, "reference.txt"), "w") as f:
        f.write("\n".join(lines) + "\n")
    print("hop %d: %d windows in %d chunks of up to %d windows -> %s"
          % (args.hop, sum(len(v) for v in ferr), n_chunks, wmax, out))


def compare(args):
    ferr = list(np.load(os.path.join(os.path.abspath(args.out), "reference.npz"), allow_pickle=True)["ferr"])

    # board_uart.py writes "<epoch ms> <line>"
    text = [re.sub(r"^\d+ ", "", l.rstrip("\r\n")) for l in open(args.log, errors="replace")]
    board, cur, last = {}, None, None
    for l in text:
        m = re.match(r"Test (FHI|FHI-BREAK)$", l.strip())
        if m:
            cur = 0 if m.group(1) == "FHI" else 1
        m = re.match(r"(\d+) Average window error: ([\d.]+)", l.strip())
        if m and cur is not None:
            board[(cur, int(m.group(1)))] = [m.group(2), None]
            last = (cur, int(m.group(1)))
        m = re.match(r"Average window score: ([\d.]+)", l.strip())
        if m and cur is not None and last in board:
            board[last][1] = m.group(1)

    print("%-10s %4s  %10s %10s %8s  %s" % ("set", "ride", "device", "main.py", "dev-py",
                                            "score device / main.py"))
    i = 0
    for s, name, _ in SETS:
        for n in range(1, RIDES + 1):
            fe = sum(ferr[i].tolist()) / len(ferr[i])
            d = board.get((s, n))
            if d:
                print("%-10s %4d  %10s %10.6f %+7.2f%%  %s / %.6f"
                      % (name, n, d[0], fe, 100 * (float(d[0]) - fe) / fe, d[1], 100 / (1 + fe)))
            else:
                print("%-10s %4d  %10s %10.6f" % (name, n, "-", fe))
            i += 1
    res = [l for l in text if "RESULT:" in l]
    print("\nrides reported by the device: %d of %d" % (len(board), len(SETS) * RIDES))
    print(res[-1].strip() if res else "no RESULT line")
    return 0 if len(board) == len(SETS) * RIDES and res and "PASS" in res[-1] else 1


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    e = sub.add_parser("export")
    e.add_argument("--hop", type=int, default=1)
    e.add_argument("--ref", default=os.path.expanduser("~/maintenance_prediction"))
    e.add_argument("--out", required=True)
    e.add_argument("--model", default="models/daeparam_fhi.pt",
                   help="float state dict, relative to --ref (or absolute)")
    c = sub.add_parser("compare")
    c.add_argument("--out", required=True)
    c.add_argument("--log", required=True)
    args = ap.parse_args()
    if args.cmd == "export":
        export(args)
        return 0
    return compare(args)


if __name__ == "__main__":
    sys.exit(main())
