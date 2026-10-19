#!/usr/bin/env python3
"""Whole rides for sw/SoC/examples/ae_ride_coproc: the reference's fault test
(deep_ae_param_fault_test() in ~/maintenance_prediction) on the co-processor.

    ~/maintenance_prediction/.venv/bin/python sw/host/ae_ride_coproc.py export \
        --hop 1 --out <dir>
    python3 sw/host/ae_ride_coproc.py compare --out <dir> --log <uart log>

export: every window of FHI rides 1-10 and FHI-BREAK rides 1-10, at the given
hop (the reference scores at hop 1), is scored twice:
  - float, exactly as the reference does (get_slice_params, models/daeparam_fhi.pt,
    sum |recon - x| per window, averaged per ride): what main.py prints;
  - integer, as the device does (fixed_features + int_forward of the network
    build() quantises, checked against weights_i12.h and the golden windows):
    what RM A must give bit for bit.
Every ride is cut into chunks of whole windows that fit NNMEM (2,730 samples
when windows can start at odd samples, see main.c; 5,461 otherwise). Writes
into <dir>: chunks/cNNNN.bin (int16 Q2.14 samples), feed.gdb (restores each
chunk into NNMEM at the device's ride_wait_chunk() and fills ride_ctl),
reference.txt (both reports in main.py's format), reference.npz.

With --qonnx <file> (step 18, RMs F and Q), the integer scores are those of that
Brevitas QONNX model (lib/qonnx_int.py, checked against golden_rm_q.h) instead of
RM A's int12 network; --model then only gives the float column.

If --model is not the network RM A carries (main.py retrains and overwrites
models/daeparam_fhi.pt on every run), the export warns and the device only
reports its scores; the comparison then shows how far the two networks differ.

compare: the device's report (UART log of uart_log.py) against both references.
"""

import argparse
import os
import re
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
AE_COMMON = os.path.join(ROOT, "sw", "SoC", "examples", "ae_common")

WINDOW = 208
FEAT_SHIFT = 14
NNMEM_BASE = 0x50000
NNMEM_BYTES = 0x8000
SAMPLE_BYTES = 6
SETS = [(0, "FHI", "data/FHI.npz"), (1, "FHI-BREAK", "data/FHI-BREAK.npz")]
RIDES = 10


def ratio6(num, den):
    """main.c's print_ratio(): num / den with 6 decimals, rounded half up."""
    micro = (num * 1000000 + den // 2) // den
    return "%d.%06d" % (micro // 1000000, micro % 1000000)


def int_lines(sum_, n):
    den = n << FEAT_SHIFT
    return ratio6(sum_, den), ratio6(100 * den, den + sum_)


def max_samples(hop):
    return NNMEM_BYTES // 2 // SAMPLE_BYTES if hop % 2 else NNMEM_BYTES // SAMPLE_BYTES


def export(args):
    out = os.path.abspath(args.out)
    os.makedirs(os.path.join(out, "chunks"), exist_ok=True)

    sys.path.insert(0, HERE)
    from nn_rm_export import c_array, c_array_nd, check_against_header, trunc16  # noqa: E402

    os.chdir(args.ref)
    sys.path.insert(0, args.ref)
    import torch
    import scripts.export_weights_c as ref
    from lib.model import DAEParam
    from lib.utils import (get_indexed_sample_from_data, get_window_slices_from_sample,
                           get_slice_params, load_model)
    from lib.fixed_features import fixed_features, to_fixed

    # The integer network, as on the device
    # main.py retrains (no seed) and overwrites the model; RM A keeps the network
    # it was built with. Only when they agree can the device be checked.
    if args.qonnx:
        from lib.qonnx_int import QonnxInt
        qref = QonnxInt(os.path.abspath(os.path.join(ROOT, args.qonnx)) if not os.path.isabs(args.qonnx)
                        else args.qonnx)
        int_forward = lambda f: qref.forward(f)
        golden = open(os.path.join(AE_COMMON, "golden.h")).read()
        graw = c_array_nd(golden, "ae_golden_raw").reshape(-1, WINDOW, 3)
        gf = np.stack([fixed_features(w) for w in graw]).astype(np.int64)
        want = c_array(open(os.path.join(AE_COMMON, "golden_rm_q.h")).read(), "rm_q_golden_score")
        if not np.array_equal(np.abs(trunc16(qref.forward(gf)) - gf).sum(1), want):
            raise SystemExit("QONNX reference does not reproduce golden_rm_q.h")
        print("QONNX integer network reproduces the golden windows of RMs F and Q")
        check = 2       # nn_rm_reference() of RMs F and Q (nn_rm_table.h)
    else:
        _, _, _, L, scales, _, _, _ = ref.build(args.model)
        int_forward = lambda f: ref.int_forward(f, L, scales)[0]
        try:
            check_against_header(L, ref.in_scale_recip(scales), os.path.join(AE_COMMON, "weights_i12.h"))
            check = 1
        except SystemExit as e:
            check = 0
            print("WARNING: %s is not RM A's network (%s): the device's scores will not be checked"
                  % (args.model, e))
    if check and not args.qonnx:
        golden = open(os.path.join(AE_COMMON, "golden.h")).read()
        graw = c_array_nd(golden, "ae_golden_raw").reshape(-1, WINDOW, 3)
        gf = np.stack([fixed_features(w) for w in graw]).astype(np.int64)
        gr, _ = ref.int_forward(gf, L, scales)
        if not np.array_equal(np.abs(trunc16(gr) - gf).sum(1), c_array(golden, "ae_golden_score")):
            raise SystemExit("integer reference does not reproduce golden.h")
        print("integer network equals weights_i12.h and reproduces the golden windows")

    model = load_model(DAEParam(21), args.model)

    st = os.stat(args.model)
    model_id = "%s %d %d %s" % (os.path.abspath(args.model), st.st_size, st.st_mtime_ns, args.qonnx or "")
    cache = os.path.join(out, "reference.npz")
    if os.path.exists(cache) and int(np.load(cache)["hop"]) == args.hop \
            and str(np.load(cache)["model"]) == model_id:
        print("references from %s" % cache)
        z = np.load(cache, allow_pickle=True)
        iscores, ferr = list(z["iscores"]), list(z["ferr"])
    else:
        iscores, ferr = [], []
        for s, name, npz in SETS:
            for n in range(1, RIDES + 1):
                raw = get_indexed_sample_from_data(npz, n)
                wins = get_window_slices_from_sample(raw, WINDOW, args.hop)
                fi = np.stack([fixed_features(to_fixed(w)) for w in wins]).astype(np.int64)
                rec = int_forward(fi)
                if np.abs(rec).max() > 32767:
                    print("  note: %s %d: last layer wraps in int16 (as in C)" % (name, n))
                iscores.append(np.abs(trunc16(rec) - fi).sum(1))
                x = torch.tensor(np.stack([get_slice_params(w) for w in wins]), dtype=torch.float32)
                with torch.no_grad():
                    # per window, as get_sample_error() accumulates .item()s
                    ferr.append((model(x) - x).abs().sum(1).double().numpy())
                print("%s ride %2d: %6d samples, %6d windows" % (name, n, len(raw), len(wins)))
        np.savez(cache, hop=args.hop, model=model_id, iscores=np.array(iscores, dtype=object),
                 ferr=np.array(ferr, dtype=object))

    # Chunks and the GDB feed
    q_all = []
    for s, name, npz in SETS:
        for n in range(1, RIDES + 1):
            q_all.append(to_fixed(get_indexed_sample_from_data(npz, n)).astype("<i2"))
    wmax = (max_samples(args.hop) - WINDOW) // args.hop + 1
    gdb = ["b ride_wait_chunk", "b _exit_wfi_ok", "b _exit_wfi_error", "c"]
    n_chunks, i = 0, 0
    for s, name, npz in SETS:
        for n in range(1, RIDES + 1):
            q, sc = q_all[i], iscores[i].astype(np.int64)
            i += 1
            for a in range(0, len(sc), wmax):
                b = min(a + wmax, len(sc))
                lo, hi = a * args.hop, (b - 1) * args.hop + WINDOW
                path = os.path.join(out, "chunks", "c%04d.bin" % n_chunks)
                with open(path, "wb") as f:
                    f.write(q[lo:hi].tobytes())
                csc = sc[a:b]
                exp_sum = int(csc.sum()) & 0xFFFFFFFF
                exp_wsum = int((csc * np.arange(1, len(csc) + 1)).sum()) & 0xFFFFFFFF
                gdb += ["# chunk %d: %s ride %d, windows %d-%d, samples %d-%d"
                        % (n_chunks, name, n, a, b - 1, lo, hi - 1),
                        "echo chunk %d/@N@: %s ride %d\\n" % (n_chunks + 1, name, n),
                        "restore %s binary 0x%x" % (path, NNMEM_BASE)]
                for k, v in (("set", s), ("ride", n), ("last", int(b == len(sc))), ("hop", args.hop),
                             ("n_samples", hi - lo), ("n_windows", b - a),
                             ("exp_sum", exp_sum), ("exp_wsum", exp_wsum), ("check", check),
                             ("cmd", 1)):
                    gdb.append("set var ride_ctl.%s = %du" % (k, v))
                gdb.append("c")
                n_chunks += 1
    gdb += ["# end of the run", "set var ride_ctl.cmd = 0u", "c"]
    with open(os.path.join(out, "feed.gdb"), "w") as f:
        f.write("\n".join(gdb).replace("@N@", str(n_chunks)) + "\n")

    # Both reports, in main.py's format
    lines = ["# float, as main.py (reference)"]
    ilines = ["# integer, %s" % (("as the device must print it (RMs F, Q: %s)" % args.qonnx) if args.qonnx else
                                  "as the device must print it (RM A)" if check else
                                  "of this model (not RM A's: the device will differ)")]
    i = 0
    for s, name, npz in SETS:
        lines.append("Test %s" % name)
        ilines.append("Test %s" % name)
        for n in range(1, RIDES + 1):
            e = sum(ferr[i].tolist()) / len(ferr[i])
            lines += ["%d Average window error: %f" % (n, e), "Average window score: %f" % (100 / (1 + e))]
            ie, isc = int_lines(int(iscores[i].sum()), len(iscores[i]))
            ilines += ["%d Average window error: %s" % (n, ie), "Average window score: %s" % isc]
            i += 1
    with open(os.path.join(out, "reference.txt"), "w") as f:
        f.write("\n".join(lines + [""] + ilines) + "\n")
    print("hop %d: %d windows in %d chunks of up to %d windows -> %s"
          % (args.hop, sum(len(v) for v in iscores), n_chunks, wmax, out))


def compare(args):
    z = np.load(os.path.join(os.path.abspath(args.out), "reference.npz"), allow_pickle=True)
    iscores, ferr = list(z["iscores"]), list(z["ferr"])

    # uart_log.py writes "<epoch ms> <line>"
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

    print("%-10s %4s  %10s %10s %10s %8s  %s" % ("set", "ride", "device", "integer", "main.py",
                                                  "dev-py", "score device / main.py"))
    exact, i = 0, 0
    for s, name, _ in SETS:
        for n in range(1, RIDES + 1):
            ie, isc = int_lines(int(iscores[i].sum()), len(iscores[i]))
            fe = sum(ferr[i].tolist()) / len(ferr[i])
            d = board.get((s, n))
            if d:
                exact += (d[0] == ie and d[1] == isc)
                print("%-10s %4d  %10s %10s %10.6f %+7.2f%%  %s / %.6f"
                      % (name, n, d[0], ie, fe, 100 * (float(d[0]) - fe) / fe, d[1], 100 / (1 + fe)))
            else:
                print("%-10s %4d  %10s %10s %10.6f" % (name, n, "-", ie, fe))
            i += 1
    res = [l for l in text if "RESULT:" in l]
    print("\ndevice lines equal to the integer reference: %d of %d" % (exact, len(SETS) * RIDES))
    if res and "DONE" in res[-1]:
        print("(the host model is not RM A's network, so the device is not expected to match)")
    print(res[-1].strip() if res else "no RESULT line")
    return 0 if exact == len(SETS) * RIDES and res and "PASS" in res[-1] else 1


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    e = sub.add_parser("export")
    e.add_argument("--hop", type=int, default=1)
    e.add_argument("--ref", default=os.path.expanduser("~/maintenance_prediction"))
    e.add_argument("--out", required=True)
    e.add_argument("--model", default="models/daeparam_fhi.pt",
                   help="float state dict, relative to --ref (or absolute)")
    e.add_argument("--qonnx", help="Brevitas QONNX model of RMs F and Q (step 18), relative to "
                   "the repository (or absolute): the integer reference instead of RM A's")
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
