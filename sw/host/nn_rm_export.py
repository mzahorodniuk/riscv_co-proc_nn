#!/usr/bin/env python3
"""Shared helpers of the RM exporters (sw/host/nn_hls_export.py,
nn_finn_export.py) and the host tools (ae_ride_coproc.py, nn_eval_models.py).

Library only: the hand-written int12 RMs this file once exported (A, B, C) are
gone from the co-processor. What stays:
  - build_net(): the reference's quantisation (build() of export_weights_c.py,
    generalised to any layer chain nn_arch.DAEArch(dims): per-row int12
    weights, one calibrated activation scale per layer boundary, Q30
    multipliers), the int12 comparison column of the HLS exporter;
  - the raw windows of the tests (edge_windows, golden_index, check_golden);
  - the writers of vectors_<rm>.txt, fvectors_<rm>.txt and golden_rm_<rm>.h;
  - c_array / c_array_nd (C headers back into numpy), trunc16 (C's int16 cast).
"""
import os
import re

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
AE_COMMON = os.path.join(ROOT, "sw", "SoC", "examples", "ae_common")

WQMAX = 2047
AQMAX = 2047
N_GOLDEN = 8


def c_array(text, name):
    """Integer contents of `static const <type> <name>[...] = { ... };`."""
    m = re.search(r"\b%s\[[^\]]*\]\s*=\s*\{([^}]*)\}" % re.escape(name), text)
    if not m:
        raise SystemExit("%s not found in weights header" % name)
    return np.array([int(v) for v in m.group(1).replace("\n", " ").split(",") if v.strip()],
                    dtype=np.int64)


def build_net(ref, model_path, dims):
    """The reference's build() for any DAEArch(dims) (the reference hard-codes
    DAEParam(21)): returns L, scales, feats_q214, windows, tags as build() does."""
    import torch
    from nn_arch import DAEArch, relu_after
    from lib.fixed_features import fixed_features, to_fixed, SCALE

    relu = relu_after(dims)
    ae = DAEArch(dims)
    ae.load_state_dict(torch.load(model_path, map_location="cpu"))
    ae.eval()
    layers = ae.linears()
    biases = [l.bias.detach().numpy().astype(np.float64) for l in layers]

    windows, tags = ref._all_windows()
    feats_q214 = np.stack([fixed_features(to_fixed(w)) for w in windows]).astype(np.int64)

    # _calibrate() with this network's ReLU placement
    scales = []
    x = feats_q214.astype(np.float64) / SCALE
    scales.append(np.abs(x).max() / AQMAX)
    for li, l in enumerate(layers):
        W = l.weight.detach().numpy().astype(np.float64)
        x = x @ W.T + biases[li][None, :]
        if relu[li]:
            x = np.maximum(x, 0.0)
        if li == len(layers) - 1:
            scales.append(1.0 / SCALE)
        else:
            m = np.abs(x).max()
            scales.append((m if m > 0 else 1.0) / AQMAX)

    L = []
    for li, l in enumerate(layers):
        W = l.weight.detach().numpy().astype(np.float64)
        wc, ws = ref._qcode_per_row(W, WQMAX)
        s_x, s_y = scales[li], scales[li + 1]
        bias_acc = np.round(biases[li] / (s_x * ws)).astype(np.int64)
        mul = np.round((s_x * ws) / s_y * (1 << ref.REQUANT_SHIFT)).astype(np.int64)
        L.append(dict(wc=wc, ws=ws, bias_acc=bias_acc, mul=mul, s_x=s_x, s_y=s_y,
                      relu=relu[li], n_in=W.shape[1], n_out=W.shape[0]))
    return L, scales, feats_q214, windows, tags


def c_array_nd(text, name):
    """Flat integer contents of a multi-dimensional C array initialiser."""
    m = re.search(r"\b%s(?:\[[^\]]*\])+\s*=\s*\{([^}]*)\}" % re.escape(name), text)
    if not m:
        raise SystemExit("%s not found" % name)
    return np.array([int(v) for v in m.group(1).replace("\n", " ").split(",") if v.strip()],
                    dtype=np.int64)


def edge_windows(rng, n_random):
    """Raw windows (int16 Q2.14, [208][3]) beyond the dataset, for the feature unit:
    full-range and dataset-range noise, -32768 samples (the int16 casts of peak and
    rms), constant axes (V = 0, den = 0) and exactly (anti-)correlated axes (the
    +-16384 clamp)."""
    n = 208
    w = []
    for _ in range(n_random):
        w.append(rng.integers(-32768, 32768, size=(n, 3)))
    for _ in range(n_random):
        w.append(rng.integers(-17000, 17000, size=(n, 3)))
    w.append(np.full((n, 3), -32768))
    w.append(np.full((n, 3), 32767))
    w.append(np.zeros((n, 3), dtype=np.int64))
    alt = np.where(np.arange(n) % 2 == 0, -32768, 32767)
    w.append(np.stack([alt, alt, -alt - 1], 1))
    for _ in range(8):
        x = rng.integers(-32768, 32768, size=n)
        c = rng.integers(-32768, 32768)
        w.append(np.stack([x, np.full(n, c), x], 1))           # y constant, z = x
        w.append(np.stack([x, -np.clip(x, -32767, 32767), np.full(n, c)], 1))  # y = -x
        w.append(np.stack([x // 2, x, x // 4 - 7], 1))          # near-linear
    spike = np.zeros((n, 3), dtype=np.int64)
    spike[17] = (-32768, 32767, -1)
    w.append(spike)
    return [np.asarray(v, dtype=np.int64) for v in w]


def trunc16(v):
    """C's (int16_t) cast of an int32 value."""
    return ((np.asarray(v, dtype=np.int64) + 32768) % 65536) - 32768


def golden_index(n_windows):
    """Dataset indices of the 8 golden windows (the windows of golden.h)."""
    step = max(1, n_windows // N_GOLDEN)
    return list(range(0, n_windows, step))[:N_GOLDEN]


def check_golden(windows, feats, idx):
    """Raw dataset windows (int16 Q2.14); checks that golden.h holds windows idx."""
    from lib.fixed_features import to_fixed  # noqa: E402
    raw_d = [to_fixed(w) for w in windows]
    if not np.array_equal(trunc16(feats), feats):
        raise SystemExit("a dataset feature exceeds int16")
    gtext = open(os.path.join(AE_COMMON, "golden.h")).read()
    graw = c_array_nd(gtext, "ae_golden_raw").reshape(N_GOLDEN, 208, 3)
    gfeat = c_array_nd(gtext, "ae_golden_feat").reshape(N_GOLDEN, 21)
    for g, i in enumerate(idx):
        if not (np.array_equal(graw[g], raw_d[i]) and np.array_equal(gfeat[g], feats[i])):
            raise SystemExit("golden window %d differs from golden.h" % g)
    return raw_d


def write_vectors(path, n_lat, groups):
    """Simulation vectors: a header "<vectors> <latent width>", then one line per vector
      <kind> 21 x feature  21 x recon  score  n_lat x latent
    groups: (kind, feats, recons, scores, latents or None = not checked: -99999)"""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write("%d %d\n" % (sum(len(g[1]) for g in groups), n_lat))
        for kind, fs, rs, scs, lats in groups:
            for i in range(len(fs)):
                lat = " ".join(str(int(v)) for v in lats[i]) if lats is not None \
                    else " ".join(["-99999"] * n_lat)
                f.write(kind + " " + " ".join(str(int(v)) for v in fs[i]) + " " +
                        " ".join(str(int(v)) for v in rs[i]) + " %d " % scs[i] + lat + "\n")


def write_fvectors(path, groups):
    """Feature-unit vectors (step 11): a header "<windows>", then one line per window
      <kind> 624 x raw  21 x feature  score
    groups: (kind, raws, feats, scores)"""
    with open(path, "w") as f:
        f.write("%d\n" % sum(len(g[1]) for g in groups))
        for kind, raws, fs, scs in groups:
            for r, fv, sc in zip(raws, fs, scs):
                f.write(kind + " " + " ".join(str(int(v)) for v in r.reshape(-1)) + " " +
                        " ".join(str(int(v)) for v in fv) + " %d\n" % sc)


def write_golden_h(path, tool, rm, rm_id, crc, model, recon, score):
    """Expected co-processor results of the 8 golden windows (recon, score: one row each)."""
    guard = "AE_GOLDEN_RM_%s_H" % rm.upper()
    with open(path, "w") as f:
        f.write("// Generated by %s -- do not edit.\n" % tool)
        f.write("// Expected co-processor results of the 8 golden windows for RM %s (%s).\n"
                % (rm.upper(), model))
        f.write("#ifndef %s\n#define %s\n\n#include <stdint.h>\n\n" % (guard, guard))
        f.write("#define RM_%s_ID 0x%08Xu\n#define RM_%s_CRC 0x%08Xu\n\n" % (rm.upper(), rm_id, rm.upper(), crc))
        f.write("static const int16_t rm_%s_golden_recon[%d][21] = {\n" % (rm, len(recon)))
        for r in recon:
            f.write("    {" + ", ".join(str(int(v)) for v in r) + "},\n")
        f.write("};\n\nstatic const int32_t rm_%s_golden_score[%d] = {" % (rm, len(score)))
        f.write(", ".join(str(int(s)) for s in score) + "};\n\n#endif\n")
