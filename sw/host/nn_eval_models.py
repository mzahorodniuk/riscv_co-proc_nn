#!/usr/bin/env python3
"""Anomaly-detection quality of each network RM, with the integer datapath the
co-processor runs (bit-exact: nn_rm_export.py's quantisation + the reference's
int_forward(), the unit testbench checks the RTL against exactly these values).

    ~/maintenance_prediction/.venv/bin/python sw/host/nn_eval_models.py \
        --out doc/figures/stage2_models.json

For every hop-104 window of FHI rides 1-10 (healthy) and FHI-BREAK rides 1-10
(faulty): the integer score and the float score of the same network. Reports
per RM: parameters, MACs, per-ride mean scores, the healthy/faulty margin
(smallest faulty ride mean minus largest healthy ride mean, in Q2.14 units and
relative to the healthy maximum), the window-level ROC AUC, and how far the
integer score is from the float one.
"""
import argparse
import json
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))

RMS = [
    ("A", "models/daeparam_fhi.pt", "21-32-2-32-21"),
    ("B", "models/quantized/daeparam_mxfp8_e4m3.pt", "21-32-2-32-21"),
    ("C", os.path.join(ROOT, "sw/host/models/daearch_c.pt"), "21-24-12-3-12-24-21"),
]


def auc(neg, pos):
    """P(score of a faulty window > score of a healthy one), ties count half."""
    neg = np.sort(np.asarray(neg, dtype=np.float64))
    pos = np.asarray(pos, dtype=np.float64)
    lo = np.searchsorted(neg, pos, side="left")
    hi = np.searchsorted(neg, pos, side="right")
    return float((lo + 0.5 * (hi - lo)).sum() / (len(neg) * len(pos)))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", required=True)
    ap.add_argument("--ref", default=os.path.expanduser("~/maintenance_prediction"))
    args = ap.parse_args()
    out = os.path.join(ROOT, args.out)

    sys.path.insert(0, HERE)
    import nn_rm_export as ex  # noqa: E402
    from nn_arch import parse_dims, DAEArch  # noqa: E402
    os.chdir(args.ref)
    sys.path.insert(0, args.ref)
    import torch  # noqa: E402
    import scripts.export_weights_c as ref  # noqa: E402
    from lib.fixed_features import SCALE  # noqa: E402

    res = {}
    for name, model, dims_s in RMS:
        dims = parse_dims(dims_s)
        L, scales, feats, windows, tags = ex.build_net(ref, model, dims)
        recon, _ = ref.int_forward(feats, L, scales)
        recon = ex.trunc16(recon)
        iscore = np.abs(recon - feats).sum(1)

        ae = DAEArch(dims)
        ae.load_state_dict(torch.load(model, map_location="cpu"))
        ae.eval()
        with torch.no_grad():
            x = torch.tensor(feats.astype(np.float64) / SCALE, dtype=torch.float32)
            fscore = (ae(x).numpy().astype(np.float64) - feats / SCALE)
        fscore = np.abs(fscore).sum(1) * SCALE

        rides = {}
        for lab, key in ((0, "healthy"), (1, "faulty")):
            rides[key] = {"int": [], "float": []}
            for n in range(1, 11):
                m = (tags[:, 0] == lab) & (tags[:, 1] == n)
                rides[key]["int"].append(float(iscore[m].mean()))
                rides[key]["float"].append(float(fscore[m].mean()))
        hmax, fmin = max(rides["healthy"]["int"]), min(rides["faulty"]["int"])
        fhmax, ffmin = max(rides["healthy"]["float"]), min(rides["faulty"]["float"])
        h = tags[:, 0] == 0
        n_par = sum(l["n_in"] * l["n_out"] + l["n_out"] for l in L)
        n_mac = sum(l["n_in"] * l["n_out"] for l in L)
        rel = np.abs(iscore - fscore) / np.maximum(fscore, 1.0)
        res[name] = {
            "model": os.path.basename(model),
            "dims": dims,
            "params": int(n_par),
            "macs": int(n_mac),
            "windows": {"healthy": int(h.sum()), "faulty": int((~h).sum())},
            "ride_mean": rides,
            "margin_int": fmin - hmax,
            "margin_int_rel": (fmin - hmax) / hmax,
            "margin_float": ffmin - fhmax,
            "margin_float_rel": (ffmin - fhmax) / fhmax,
            "auc_int": auc(iscore[h], iscore[~h]),
            "auc_float": auc(fscore[h], fscore[~h]),
            "int_vs_float_rel_median": float(np.median(rel)),
            "int_vs_float_rel_p95": float(np.percentile(rel, 95)),
            "window_scores_int": {"healthy": iscore[h].astype(int).tolist(),
                                  "faulty": iscore[~h].astype(int).tolist()},
        }
        r = res[name]
        print("RM %s %s: %d params, %d MACs; ride margin int %+.0f (%+.1f%%), float %+.0f (%+.1f%%); "
              "AUC int %.4f float %.4f; |int-float|/float median %.2f%% p95 %.2f%%"
              % (name, "-".join(map(str, dims)), r["params"], r["macs"], r["margin_int"],
                 100 * r["margin_int_rel"], r["margin_float"], 100 * r["margin_float_rel"],
                 r["auc_int"], r["auc_float"], 100 * r["int_vs_float_rel_median"],
                 100 * r["int_vs_float_rel_p95"]))

    os.makedirs(os.path.dirname(out), exist_ok=True)
    json.dump(res, open(out, "w"), indent=1)
    print("wrote %s" % out)


if __name__ == "__main__":
    main()
