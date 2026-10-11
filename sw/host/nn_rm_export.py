#!/usr/bin/env python3
"""Export one autoencoder network as an NN co-processor Reconfigurable Module.

Run with the Python reference's venv:

    ~/maintenance_prediction/.venv/bin/python sw/host/nn_rm_export.py --rm a
    ~/maintenance_prediction/.venv/bin/python sw/host/nn_rm_export.py --rm b \
        --model models/quantized/daeparam_mxfp8_e4m3.pt
    ~/maintenance_prediction/.venv/bin/python sw/host/nn_rm_export.py --rm c \
        --model sw/host/models/daearch_c.pt --dims 21-24-12-3-12-24-21

Writes:
  hw/xilinx/rtl/coproc/rm_<rm>/nn_weights_pkg.sv   weights, biases, multipliers,
                                                   input scale, RM_ID, CRC
  hw/sim/coproc_rm/vectors_<rm>.txt                expected outputs for simulation
  hw/sim/coproc_rm/fvectors_<rm>.txt               raw windows with their expected
                                                   features and score (step 11)
  sw/SoC/examples/ae_common/golden_rm_<rm>.h       expected recon/score of the
                                                   8 golden windows on the board

The network is quantised with the reference's rules (build() of
export_weights_c.py, generalised here to any layer chain nn_arch.DAEArch(dims):
per-row int12 weights, one calibrated activation scale per layer boundary, Q30
multipliers) and the expected values come from the reference's int_forward(),
with the one difference of the C port applied: the last layer is cast to int16
(truncation). For RM A the network is checked against weights_i12.h, which
also checks that the generalised build() equals the reference's.

Weight layout: output-stationary, N_MAC lanes. Output o of a layer is lane
o % N_MAC in pass o // N_MAC; lane j's ROM holds, per layer and pass, the n_in
weights of its output row (zeros where the pass has no output for that lane).
"""
import argparse
import os
import re
import sys
import zlib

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


def check_against_header(L, recip, header_path):
    """RM A must be exactly the network the CPU runs (weights_i12.h)."""
    text = open(header_path).read()
    m = re.search(r"#define\s+AE_IN_SCALE_RECIP_Q30\s+(-?\d+)", text)
    if int(m.group(1)) != recip:
        raise SystemExit("AE_IN_SCALE_RECIP_Q30 differs from build()")
    for i, lay in enumerate(L):
        for key, name in (("wc", "ae_qw%d" % i), ("bias_acc", "ae_qb%d" % i), ("mul", "ae_qm%d" % i)):
            if not np.array_equal(np.asarray(lay[key]).reshape(-1), c_array(text, name)):
                raise SystemExit("%s differs between build() and %s" % (name, header_path))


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


def lane_layout(L, n_mac):
    """Per-lane weight ROMs and per-layer (base, passes)."""
    rom = [[] for _ in range(n_mac)]
    layers = []
    for lay in L:
        n_in, n_out = lay["n_in"], lay["n_out"]
        passes = (n_out + n_mac - 1) // n_mac
        base = len(rom[0])
        for p in range(passes):
            for j in range(n_mac):
                o = p * n_mac + j
                row = lay["wc"][o] if o < n_out else np.zeros(n_in, dtype=np.int64)
                rom[j].extend(int(v) for v in row)
        layers.append(dict(n_in=n_in, n_out=n_out, passes=passes, wbase=base,
                           relu=bool(lay["relu"])))
    return rom, layers


def sv_list(vals, width, signed, per_line=12, indent="      "):
    out = []
    for i in range(0, len(vals), per_line):
        chunk = []
        for v in vals[i:i + per_line]:
            v = int(v)
            if signed and v < 0:
                chunk.append("-%d'sd%d" % (width, -v))
            else:
                chunk.append("%d'%sd%d" % (width, "s" if signed else "", v))
        out.append(indent + ", ".join(chunk))
    return ",\n".join(out)


def write_pkg(path, rm, rm_id, crc, recip, n_mac, rom, layers, L, model, lat_layer):
    depth = len(rom[0])
    bias = np.concatenate([lay["bias_acc"] for lay in L])
    mul = np.concatenate([lay["mul"] for lay in L])
    obase = np.cumsum([0] + [lay["n_out"] for lay in layers])[:-1]
    lines = [
        "// Generated by sw/host/nn_rm_export.py -- do not edit.",
        "// Reconfigurable Module %s: %s" % (rm.upper(), model),
        "",
        "package nn_weights_pkg;",
        "",
        "  localparam logic [31:0] RM_ID          = 32'h%08X;" % rm_id,
        "  localparam logic [31:0] WEIGHT_CRC     = 32'h%08X;  // CRC-32 of the weights, biases, multipliers" % crc,
        "  localparam logic [31:0] IN_SCALE_RECIP = 32'd%d;  // Q30, Q2.14 feature -> layer-0 code" % recip,
        "",
        "  localparam int unsigned N_MAC    = %d;" % n_mac,
        "  localparam int unsigned N_LAYERS = %d;" % len(layers),
        "  localparam int unsigned N_OUTS   = %d;  // outputs of all layers (bias/multiplier ROM depth)" % len(bias),
        "  localparam int unsigned W_DEPTH  = %d;  // per-lane weight ROM depth" % depth,
        "  localparam int unsigned MAX_W    = %d;  // widest layer (activation buffer depth)" %
        max(max(l["n_in"], l["n_out"]) for l in layers),
        "  localparam int unsigned LAT_LAYER = %d;  // layer whose output is the latent" % lat_layer,
        "  localparam int unsigned N_LAT    = %d;  // latent width" % layers[lat_layer]["n_out"],
        "",
        "  localparam int unsigned LAYER_N_IN   [N_LAYERS] = '{%s};" % ", ".join(str(l["n_in"]) for l in layers),
        "  localparam int unsigned LAYER_N_OUT  [N_LAYERS] = '{%s};" % ", ".join(str(l["n_out"]) for l in layers),
        "  localparam int unsigned LAYER_PASSES [N_LAYERS] = '{%s};" % ", ".join(str(l["passes"]) for l in layers),
        "  localparam int unsigned LAYER_WBASE  [N_LAYERS] = '{%s};" % ", ".join(str(l["wbase"]) for l in layers),
        "  localparam int unsigned LAYER_OBASE  [N_LAYERS] = '{%s};" % ", ".join(str(int(v)) for v in obase),
        "  localparam bit          LAYER_RELU   [N_LAYERS] = '{%s};" % ", ".join("1'b%d" % int(l["relu"]) for l in layers),
        "",
        "  // Weight ROM, [lane][address]: int12 codes",
        "  localparam logic signed [11:0] W_ROM [N_MAC][W_DEPTH] = '{",
        ",\n".join("    '{  // lane %d\n%s\n    }" % (j, sv_list(rom[j], 12, True)) for j in range(n_mac)),
        "  };",
        "",
        "  // Bias in accumulator units and Q30 requantisation multiplier, per output",
        "  localparam logic signed [31:0] B_ROM [N_OUTS] = '{",
        sv_list(bias, 32, True, 8, "    "),
        "  };",
        "  localparam logic [31:0] M_ROM [N_OUTS] = '{",
        sv_list(mul, 32, False, 8, "    "),
        "  };",
        "",
        "endpackage",
        "",
    ]
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w").write("\n".join(lines))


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


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--rm", required=True, help="RM name: a, b, ...")
    ap.add_argument("--model", default="models/daeparam_fhi.pt",
                    help="float state dict, relative to --ref (or absolute)")
    ap.add_argument("--dims", default="21-32-2-32-21",
                    help="layer widths of the network (nn_arch.DAEArch), 21 in and out")
    ap.add_argument("--rm-id", type=lambda s: int(s, 0), default=None,
                    help="RM_ID (default 0x4E4E00<letter>)")
    ap.add_argument("--n-mac", type=int, default=8)
    ap.add_argument("--ref", default=os.path.expanduser("~/maintenance_prediction"))
    ap.add_argument("--check-header", action="store_true",
                    help="require the network to equal weights_i12.h (default for --rm a)")
    ap.add_argument("--random", type=int, default=4096, help="random feature vectors for simulation")
    args = ap.parse_args()

    rm = args.rm.lower()
    rm_id = args.rm_id if args.rm_id is not None else 0x4E4E0000 | (ord(rm[0]) & 0xFF)
    check = args.check_header or rm == "a"

    sys.path.insert(0, HERE)
    from nn_arch import parse_dims, latent_layer  # noqa: E402
    dims = parse_dims(args.dims)
    if dims[0] != 21 or dims[-1] != 21:
        raise SystemExit("the RP takes 21 features in and gives 21 out")
    lat_layer = latent_layer(dims)
    model = args.model if os.path.isabs(args.model) or not os.path.exists(os.path.join(ROOT, args.model)) \
        else os.path.join(ROOT, args.model)

    os.chdir(args.ref)
    sys.path.insert(0, args.ref)
    import scripts.export_weights_c as ref  # noqa: E402

    L, scales, feats, windows, tags = build_net(ref, model, dims)
    recip = ref.in_scale_recip(scales)
    if check:
        check_against_header(L, recip, os.path.join(AE_COMMON, "weights_i12.h"))
        print("RM %s: network equals weights_i12.h" % rm.upper())

    # Bounds the RTL relies on
    for i, lay in enumerate(L):
        if np.abs(lay["wc"]).max() > WQMAX:
            raise SystemExit("layer %d: weight code beyond 12 bits" % i)
        if lay["mul"].min() < 0 or lay["mul"].max() >= 2**31:
            raise SystemExit("layer %d: multiplier outside [0, 2^31)" % i)
        if np.abs(lay["bias_acc"]).max() >= 2**31:
            raise SystemExit("layer %d: bias beyond int32" % i)
    if not (0 < recip < 2**31):
        raise SystemExit("input reciprocal outside (0, 2^31)")

    # int_forward() takes the scales only for in_scale_recip(); pass the real list
    recon, accmax = ref.int_forward(feats, L, scales)
    if accmax + max(int(np.abs(l["bias_acc"]).max()) for l in L) >= 2**31:
        raise SystemExit("accumulator may exceed int32")
    if np.abs(recon).max() > 32767:
        raise SystemExit("last layer exceeds int16 on the dataset (C and Python would differ)")
    score = np.abs(recon - feats).sum(1)
    if score.max() >= 2**31:
        raise SystemExit("score exceeds int32")

    # Latent (output of layer lat_layer) for RDO 32.., recomputed as int_forward() does
    h = np.clip(ref._rshift_round(feats.astype(np.int64) * recip, 30), -AQMAX, AQMAX)
    for lay in L[:lat_layer + 1]:
        acc = h @ lay["wc"].T + lay["bias_acc"][None, :]
        if lay["relu"]:
            acc = np.maximum(acc, 0)
        h = np.clip(ref._rshift_round(acc * lay["mul"][None, :], ref.REQUANT_SHIFT), -AQMAX, AQMAX)
    latent = h

    # Random features over the whole int16 range: exercises clamps, ReLU and the
    # int16 cast of the last layer (C semantics: truncation)
    rng = np.random.default_rng(1)
    rfeat = rng.integers(-32768, 32768, size=(args.random, feats.shape[1]), dtype=np.int64)
    rfeat[: args.random // 4] //= 16  # a quarter in the dataset's range
    rrecon_py, _ = ref.int_forward(rfeat, L, scales)
    rrecon = trunc16(rrecon_py)
    rscore = np.abs(rrecon - rfeat).sum(1)

    rom, layers = lane_layout(L, args.n_mac)
    blob = b"".join(np.asarray(v, dtype="<i4").tobytes()
                    for lay in L for v in (lay["wc"].reshape(-1), lay["bias_acc"], lay["mul"]))
    crc = zlib.crc32(blob) & 0xFFFFFFFF

    pkg = os.path.join(ROOT, "hw", "xilinx", "rtl", "coproc", "rm_%s" % rm, "nn_weights_pkg.sv")
    write_pkg(pkg, rm, rm_id, crc, recip, args.n_mac, rom, layers, L, args.model, lat_layer)
    n_lat = latent.shape[1]

    # Simulation vectors. kind: D = dataset window (hop 104), R = random
    vec = os.path.join(ROOT, "hw", "sim", "coproc_rm", "vectors_%s.txt" % rm)
    write_vectors(vec, n_lat, [("D", feats, recon, score, latent), ("R", rfeat, rrecon, rscore, None)])

    # Board: expected results of the 8 golden windows (same windows as golden.h)
    idx = golden_index(len(windows))

    # Feature-unit vectors (step 11): raw window, the features extract_features()
    # computes (fixed_features() with C's int16 casts), and the score of the
    # network on them. kind: D = dataset, E = edge
    from lib.fixed_features import fixed_features  # noqa: E402
    raw_d = check_golden(windows, feats, idx)
    raw_e = edge_windows(np.random.default_rng(2), 64)
    feat_e = np.stack([trunc16(fixed_features(w)) for w in raw_e])
    recon_e, _ = ref.int_forward(feat_e, L, scales)
    score_e = np.abs(trunc16(recon_e) - feat_e).sum(1)
    fvec = os.path.join(ROOT, "hw", "sim", "coproc_rm", "fvectors_%s.txt" % rm)
    write_fvectors(fvec, [("D", raw_d, feats, score), ("E", raw_e, feat_e, score_e)])
    gh = os.path.join(AE_COMMON, "golden_rm_%s.h" % rm)
    write_golden_h(gh, "sw/host/nn_rm_export.py", rm, rm_id, crc, args.model,
                   [recon[i] for i in idx], [score[i] for i in idx])

    print("RM %s: %s, dims %s, latent = layer %d (%d wide)" % (rm.upper(), args.model, dims, lat_layer, n_lat))
    print("  RM_ID 0x%08X, CRC 0x%08X, IN_SCALE_RECIP %d" % (rm_id, crc, recip))
    print("  %d lanes, ROM depth %d, passes %s" % (args.n_mac, len(rom[0]), [l["passes"] for l in layers]))
    print("  accmax %d, |recon| max %d, score max %d" % (accmax, int(np.abs(recon).max()), int(score.max())))
    print("  golden scores %s" % [int(score[i]) for i in idx])
    print("  wrote %s\n        %s (%d vectors)\n        %s (%d windows)\n        %s"
          % (pkg, vec, len(feats) + len(rfeat), fvec, len(raw_d) + len(raw_e), gh))


if __name__ == "__main__":
    main()
