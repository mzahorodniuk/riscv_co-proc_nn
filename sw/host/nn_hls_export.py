#!/usr/bin/env python3
"""Export a float autoencoder through hls4ml as an HLS network RM (step 15).

Run with the hls4ml venv (hls4ml 1.3.0, torch, numpy, scipy, tqdm, matplotlib):

    ~/.venvs/hls4ml/bin/python sw/host/nn_hls_export.py --rm h            # C model only
    ~/.venvs/hls4ml/bin/python sw/host/nn_hls_export.py --rm h --synth    # + Vitis HLS

Unlike nn_rm_export.py, the network is not quantised by hand: hls4ml converts the
PyTorch model (post-training, ap_fixed) and generates its C++ (nnh()). The
hand-written HLS top hw/xilinx/hls/nn_top.cpp adds the score around it, and
Vitis HLS turns both into Verilog. Types:
  input  ap_fixed<16,2>               = the Q2.14 feature codes, unchanged
  layers ap_fixed<W,I>, I from the largest activation on the dataset (x2 headroom)
  output ap_fixed<16,2,AP_RND,AP_SAT> = Q2.14 recon, same units as RMs A/B/C

With --qonnx (step 18, RM Q) the network is not quantised by hls4ml either: it is
the Brevitas QAT model exported to QONNX by ~/maintenance_prediction's
scripts/export_qonnx.py (power-of-two scales, FLOOR), converted by hls4ml's ONNX
front-end. Its types come from the Quant nodes (the input pinned to
ap_fixed<16,2>, the Q2.14 codes), and the C model must equal the integer
reference lib/qonnx_int.py exactly, on the dataset, random and edge vectors.

    ~/.venvs/hls4ml/bin/python sw/host/nn_hls_export.py --rm q \
        --qonnx sw/host/models/qonnx/daeparam_fhi_w8a8.qonnx [--synth]

The reference is the C model of nn_top() (nn_top_tb.cpp built with g++), not the
float network: its recon and score are what the RTL must give exactly. The
float model and the hand-quantised int12 network (RM A's rules) are only printed
next to it, with the healthy/faulty separation (the accuracy gate).

Writes:
  hw/xilinx/hls/build/rm_<rm>/                   hls4ml project, C model, HLS run
  hw/xilinx/rtl/coproc/rm_<rm>/nn_weights_pkg.sv  RM_ID, CRC, shape (no ROMs)
  hw/xilinx/rtl/coproc/rm_<rm>/hls/*.v            generated RTL (--synth)
  hw/sim/coproc_rm/vectors_<rm>.txt, fvectors_<rm>.txt
  sw/SoC/examples/ae_common/golden_rm_<rm>.h

With --feat (step 15 stage 2) only the feature-extraction kernel
hw/xilinx/hls/feat/feat_top.cpp: Vitis HLS C simulation against the features of
hw/sim/coproc_rm/fvectors_a.txt (every RM's file has the same windows and
features), synthesis (the WIN loop must reach II = 1), and its Verilog into
hw/xilinx/rtl/coproc/feat_hls/ next to the wrapper nn_feat_hls.sv:

    python3 sw/host/nn_hls_export.py --feat
"""
import argparse
import glob
import math
import os
import re
import shutil
import subprocess
import sys
import zlib

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
HLS_DIR = os.path.join(ROOT, "hw", "xilinx", "hls")
AE_COMMON = os.path.join(ROOT, "sw", "SoC", "examples", "ae_common")
VITIS_HLS = "/tools/Xilinx/Vitis_HLS/2024.2/bin/vitis_hls"

ACC_GUARD = 6  # accumulator fraction bits beyond the layer result's


def int_bits(vmax):
    """Integer bits (sign included) of an ap_fixed holding [-vmax, vmax]."""
    return max(1, math.ceil(math.log2(vmax + 1e-12)) + 1)


def hls_config(hls4ml, model, feats, dims, w_bits, a_bits, reuse):
    """hls4ml configuration with the types sized from the dataset activations."""
    from nn_arch import relu_after
    cfg = hls4ml.utils.config_from_pytorch_model(model, input_shape=(dims[0],), granularity="name",
                                                 backend="Vitis")
    cfg["Model"]["Strategy"] = "Resource"
    cfg["LayerName"]["x"]["Precision"]["result"] = "ap_fixed<16,2>"
    names = [n for n in cfg["LayerName"] if n != "x"]
    dense = [n for n in names if "Precision" in cfg["LayerName"][n] and "weight" in cfg["LayerName"][n]["Precision"]]
    if len(dense) != len(dims) - 1:
        raise SystemExit("hls4ml sees %d dense layers, expected %d" % (len(dense), len(dims) - 1))
    relu = relu_after(dims)
    h = feats.astype(np.float64) / 16384.0
    in_max = 2.0  # largest |input| of the layer: the full Q2.14 range, then the previous result type's
    types = []
    for li, (name, lin) in enumerate(zip(dense, model.linears())):
        W = lin.weight.detach().numpy().astype(np.float64)
        b = lin.bias.detach().numpy().astype(np.float64)
        h = h @ W.T + b
        p = cfg["LayerName"][name]["Precision"]
        p["weight"] = "ap_fixed<%d,%d,AP_RND_CONV>" % (w_bits, int_bits(np.abs(W).max()))
        p["bias"] = "ap_fixed<%d,%d,AP_RND_CONV>" % (w_bits, int_bits(np.abs(b).max()))
        if li == len(dense) - 1:
            r_w, r_i = 16, 2
            p["result"] = "ap_fixed<16,2,AP_RND,AP_SAT>"
        else:
            r_w, r_i = a_bits, int_bits(2 * np.abs(h).max())
            p["result"] = "ap_fixed<%d,%d,AP_RND,AP_SAT>" % (r_w, r_i)
        # Accumulator: integer bits from a bound no input can exceed (no overflow),
        # fraction bits = the result's + guard bits. hls4ml's 'auto' (38 bits and
        # more) widens the accumulator muxes that dominate the area.
        acc_i = int_bits((np.abs(W).sum(1) * in_max + np.abs(b)).max())
        p["accum"] = "ap_fixed<%d,%d>" % (acc_i + (r_w - r_i) + ACC_GUARD, acc_i)
        in_max = 2.0 ** (r_i - 1)
        cfg["LayerName"][name]["ReuseFactor"] = reuse[li]
        if relu[li]:
            h = np.maximum(h, 0.0)
            act = names[names.index(name) + 1]
            cfg["LayerName"][act]["Precision"]["result"] = p["result"]
        types.append((name, p["weight"], p["accum"], p["result"], reuse[li]))
    return cfg, types, h


def ride_separation(tags, score):
    """(healthy max, faulty min) of the per-ride mean score."""
    per = {}
    for (lab, n), v in zip(map(tuple, tags), score):
        per.setdefault((int(lab), int(n)), []).append(float(v))
    hmax = max(np.mean(v) for (lab, _), v in per.items() if lab == 0)
    fmin = min(np.mean(v) for (lab, _), v in per.items() if lab == 1)
    return hmax, fmin


def run_c_model(build, fw, feats):
    """nn_top() over feats with g++ (hls4ml's ap_types): (recon [n][21], score [n])."""
    exe = os.path.join(build, "nn_top_tb")
    cmd = ["g++", "-O2", "-std=c++14", "-I" + HLS_DIR, "-I" + fw, "-I" + os.path.join(fw, "ap_types"),
           '-DWEIGHTS_DIR="%s"' % os.path.join(fw, "weights"),
           os.path.join(HLS_DIR, "nn_top_tb.cpp"), os.path.join(HLS_DIR, "nn_top.cpp"),
           os.path.join(fw, "nnh.cpp"), "-o", exe]
    subprocess.run(cmd, check=True)
    fin, fout = os.path.join(build, "features.txt"), os.path.join(build, "expected.txt")
    with open(fin, "w") as f:
        f.write("%d\n" % len(feats))
        for v in feats:
            f.write(" ".join(str(int(x)) for x in v) + "\n")
    subprocess.run([exe, fin, fout], check=True)
    out = np.loadtxt(fout, dtype=np.int64, ndmin=2)
    return out[:, :21], out[:, 21], fin, fout


def model_crc(fw):
    """CRC-32 of what defines the network: types, layer configs and weights."""
    blob = b""
    for p in [os.path.join(fw, "defines.h"), os.path.join(fw, "parameters.h")] + \
            sorted(glob.glob(os.path.join(fw, "weights", "*.txt"))):
        blob += open(p, "rb").read()
    return zlib.crc32(blob) & 0xFFFFFFFF


def write_pkg(path, rm, rm_id, crc, model, dims, lat_layer, relu, types):
    n_layers = len(dims) - 1
    lines = [
        "// Generated by sw/host/nn_hls_export.py -- do not edit.",
        "// Reconfigurable Module %s: %s through hls4ml (hls/*.v, top nn_top)" % (rm.upper(), model),
        "//   " + "\n//   ".join("%s: weight %s, accum %s, result %s, reuse %d" % t for t in types),
        "",
        "package nn_weights_pkg;",
        "",
        "  localparam logic [31:0] RM_ID      = 32'h%08X;" % rm_id,
        "  localparam logic [31:0] WEIGHT_CRC = 32'h%08X;  // CRC-32 of the hls4ml types and weights" % crc,
        "",
        "  localparam int unsigned N_MAC     = 0;  // not a lane datapath",
        "  localparam int unsigned N_LAYERS  = %d;" % n_layers,
        "  localparam int unsigned MAX_W     = %d;  // widest layer" % max(dims),
        "  localparam int unsigned LAT_LAYER = %d;  // layer whose output is the latent" % lat_layer,
        "  localparam int unsigned N_LAT     = 0;  // latent not readable (hls4ml keeps it internal)",
        "",
        "  localparam int unsigned LAYER_N_IN  [N_LAYERS] = '{%s};" % ", ".join(str(d) for d in dims[:-1]),
        "  localparam int unsigned LAYER_N_OUT [N_LAYERS] = '{%s};" % ", ".join(str(d) for d in dims[1:]),
        "  localparam bit          LAYER_RELU  [N_LAYERS] = '{%s};" % ", ".join("1'b%d" % int(r) for r in relu),
        "",
        "endpackage",
        "",
    ]
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w").write("\n".join(lines))


def synth(build, fw, fin, fout, rtl_dir, vitis_hls, tcl="nn_top.tcl", top="nn_top", env=None):
    """Vitis HLS: C simulation (0 errors), then synthesis; copy the RTL of <top>.

    rtl_dir's old <top>_*.v / <top>.v files are replaced; any other file in it
    (the feature kernel's wrapper) is kept."""
    log = os.path.join(build, "vitis_hls.log")
    if env is None:
        env = dict(NNH_FW=fw, NNH_FEATS=fin, NNH_EXPECTED=fout)
    with open(log, "w") as f:
        r = subprocess.run([vitis_hls, "-f", os.path.join(HLS_DIR, tcl)],
                           cwd=build, env=dict(os.environ, **env), stdout=f, stderr=subprocess.STDOUT)
    text = open(log).read()
    if r.returncode != 0 or "CSim done with 0 errors" not in text:
        raise SystemExit("Vitis HLS failed (C simulation or synthesis), see %s" % log)
    sol = os.path.join(build, "%s_prj" % top, "solution1")
    rpt = open(os.path.join(sol, "syn", "report", "%s_csynth.rpt" % top)).read()
    os.makedirs(rtl_dir, exist_ok=True)
    for p in glob.glob(os.path.join(rtl_dir, "%s*.v" % top)):
        os.remove(p)
    files = sorted(glob.glob(os.path.join(sol, "syn", "verilog", "*.v")))
    for p in files:
        open(os.path.join(rtl_dir, os.path.basename(p)), "w").write(inline_roms(p))
    return rpt, files


def feat_main(args):
    """--feat: the HLS feature-extraction kernel (step 15 stage 2), checked in C
    simulation against the features of fvectors_a.txt, into coproc/feat_hls/"""
    build = os.path.join(HLS_DIR, "build", "feat")
    rtl_dir = os.path.join(ROOT, "hw", "xilinx", "rtl", "coproc", "feat_hls")
    fvec = os.path.join(ROOT, "hw", "sim", "coproc_rm", "fvectors_a.txt")
    os.makedirs(build, exist_ok=True)
    rpt, files = synth(build, None, None, None, rtl_dir, args.vitis_hls, tcl=os.path.join("feat", "feat_top.tcl"),
                       top="feat_top", env=dict(FEAT_FVECTORS=fvec))
    print("feat_top: C simulation matches %s; %d RTL files in %s" % (os.path.basename(fvec), len(files), rtl_dir))
    ii = re.findall(r"Final II = (\d+), Depth = \d+, loop 'WIN'", open(os.path.join(build, "vitis_hls.log")).read())
    if ii != ["1"]:
        raise SystemExit("feat_top: WIN loop not at II = 1 (%s)" % ii)
    lat = re.search(r"\+ Latency:.*?\|\s*(\d+)\|\s*(\d+)\|", rpt, re.S)
    tot = re.search(r"\|Total\s*\|\s*(\S+)\|\s*(\S+)\|\s*(\S+)\|\s*(\S+)\|", rpt)
    print("  WIN II = 1; HLS estimate: latency %s-%s cycles; BRAM18 %s, DSP %s, FF %s, LUT %s"
          % (lat.groups() + tot.groups()))


def inline_roms(path):
    """The HLS ROMs load ./<rom>.dat with $readmemh, which Vivado's project and
    out-of-context runs and Verilator each resolve differently. Write the contents
    into the Verilog instead, so the RTL is self-contained."""
    src = open(path).read()

    def rom(m):
        name = m.group(1)
        width = int(re.search(r"parameter DataWidth = (\d+);", src).group(1))
        words = open(os.path.join(os.path.dirname(path), name)).read().split()
        return "\n".join("    %s[%d] = %d'h%s;" % (m.group(2), i, width, w) for i, w in enumerate(words))
    return re.sub(r'\$readmemh\("\./([^"]+\.dat)",\s*(\w+)\);', rom, src)


def qonnx_config(hls4ml, path, reuse):
    """The QONNX model prepared for hls4ml's ONNX front-end, and its configuration"""
    from qonnx.core.modelwrapper import ModelWrapper
    from qonnx.transformation.channels_last import ConvertToChannelsLastAndClean
    from qonnx.transformation.gemm_to_matmul import GemmToMatMul
    from qonnx.util.cleanup import cleanup_model

    m = cleanup_model(ModelWrapper(path))
    m = cleanup_model(m.transform(ConvertToChannelsLastAndClean()).transform(GemmToMatMul()))
    cfg = hls4ml.utils.config.config_from_onnx_model(m, granularity="name", backend="Vitis")
    cfg["Model"]["Strategy"] = "Resource"
    # hls4ml's default input type (fixed<16,6>) would drop four of the 14 fraction bits
    cfg["LayerName"][m.graph.input[0].name]["Precision"]["result"] = "fixed<16,2>"
    matmul = [n.name for n in m.graph.node if n.op_type == "MatMul"]
    if len(matmul) != len(reuse):
        raise SystemExit("QONNX model has %d MatMul layers, --reuse gives %d" % (len(matmul), len(reuse)))
    for name, r in zip(matmul, reuse):
        cfg["LayerName"][name]["ReuseFactor"] = r
    return m, cfg


def qonnx_accum(cfg, model, qref):
    """Accumulators exactly as wide as no input can overflow: hls4ml's defaults
    (33 bits) widen the multiply-add logic. Fraction bits = input + weight
    fraction bits, so nothing is rounded before the Quant node."""
    matmul = [n.name for n in model.graph.node if n.op_type == "MatMul"]
    x_max, x_exp = 2 ** 15, -14          # Q2.14 input
    acts = list(qref.quant.values())[1:]  # (exp, lo, hi, mode) after each layer
    out = []
    for name, (w, ew, b), act in zip(matmul, qref.layers(), acts):
        bound = int((np.abs(w).sum(1) * x_max + np.abs(b)).max())
        bits = bound.bit_length() + 1
        frac = -(x_exp + ew)
        t = "fixed<%d,%d>" % (bits, bits - frac)
        cfg["LayerName"][name]["Precision"]["accum"] = t
        cfg["LayerName"][name]["Precision"]["result"] = t
        cfg["LayerName"][name.replace("MatMul", "Add")]["Precision"]["result"] = t
        out.append(t)
        x_exp, x_max = act[0], max(abs(act[1]), abs(act[2]))
    return out


def dense_types(hm):
    """(name, weight, accum, result, reuse) of each dense layer hls4ml built"""
    out = []
    for l in hm.get_layers():
        if l.class_name != "Dense":
            continue
        out.append((l.name, str(l.get_attr("weight_t").precision), str(l.get_attr("accum_t").precision),
                    str(l.get_output_variable().type.precision), int(l.get_attr("reuse_factor"))))
    return out


def qonnx_main(args, rm, rm_id, build, rtl_dir, dims, reuse):
    """--qonnx: the Brevitas QAT network (RM Q of step 18)"""
    import nn_rm_export as rmx
    from nn_arch import latent_layer, relu_after
    qonnx_path = os.path.abspath(args.qonnx)

    os.chdir(args.ref)
    sys.path.insert(0, args.ref)
    import hls4ml  # noqa: E402
    import scripts.export_weights_c as ref  # noqa: E402
    from lib.fixed_features import fixed_features, to_fixed  # noqa: E402
    from lib.qonnx_int import QonnxInt, score as int_score  # noqa: E402

    # Dataset features, checked against the golden written with the QONNX file
    windows, tags = ref._all_windows()
    feats = np.stack([fixed_features(to_fixed(w)) for w in windows]).astype(np.int64)
    golden = np.load(args.golden) if args.golden else None
    if golden is not None and not (np.array_equal(golden["feats"], feats) and np.array_equal(golden["tags"], tags)):
        raise SystemExit("dataset features differ from %s" % args.golden)
    qref = QonnxInt(qonnx_path)

    # hls4ml: convert, write the project, build its C model
    m, cfg = qonnx_config(hls4ml, qonnx_path, reuse)
    qonnx_accum(cfg, m, qref)
    prj = os.path.join(build, "hls4ml")
    if os.path.isdir(prj):
        shutil.rmtree(prj)
    hm = hls4ml.converters.convert_from_onnx_model(
        m, hls_config=cfg, backend="Vitis", io_type="io_parallel", part="xc7a100tcsg324-1",
        clock_period=20, project_name="nnh", output_dir=prj)
    hm.compile()
    fw = os.path.join(prj, "firmware")
    if not args.dataflow:
        p = os.path.join(fw, "nnh.cpp")
        src = open(p).read()
        if "#pragma HLS DATAFLOW" not in src:
            raise SystemExit("nnh.cpp: no DATAFLOW pragma to remove")
        open(p, "w").write(src.replace("    #pragma HLS DATAFLOW\n", ""))
    types = dense_types(hm)

    # Dataset (D), random (R) and edge-window (E) features through the C model and the reference
    rng = np.random.default_rng(1)
    rfeat = rng.integers(-32768, 32768, size=(args.random, 21), dtype=np.int64)
    rfeat[: args.random // 4] //= 16
    raw_e = rmx.edge_windows(np.random.default_rng(2), 64)
    feat_e = np.stack([rmx.trunc16(fixed_features(w)) for w in raw_e])
    allf = np.concatenate([feats, rfeat, feat_e])
    recon, score, fin, fout = run_c_model(build, fw, allf)
    nd, nr = len(feats), len(rfeat)
    want = qref.forward(allf)
    bad = (recon != want).any(1) | (score != int_score(want, allf))
    if bad.any():
        raise SystemExit("nn_top() C model differs from lib/qonnx_int.py on %d of %d vectors"
                         % (int(bad.sum()), len(allf)))
    if golden is not None and not (np.array_equal(golden["recon"], recon[:nd])
                                   and np.array_equal(golden["rfeats"][: args.random], rfeat)
                                   and np.array_equal(golden["rrecon"][: args.random], recon[nd:nd + nr])):
        raise SystemExit("C model differs from %s" % args.golden)
    pred = np.asarray(hm.predict(np.ascontiguousarray(feats / 16384.0))).reshape(nd, 21)
    if not np.array_equal(np.round(pred * 16384).astype(np.int64), recon[:nd]):
        raise SystemExit("nn_top() C model differs from hls4ml's predict()")

    hmax, fmin = ride_separation(tags, score[:nd])
    print("RM %s: %s through hls4ml %s (QONNX front-end), dims %s"
          % (rm.upper(), os.path.relpath(qonnx_path, ROOT), hls4ml.__version__, dims))
    for t in types:
        print("  %-16s weight %-30s accum %-22s result %-28s reuse %d" % t)
    print("  C model == lib/qonnx_int.py on %d dataset, %d random and %d edge vectors%s"
          % (nd, nr, len(feat_e), " (and == the golden npz)" if golden is not None else ""))
    print("  per-ride mean score (Q2.14 units): healthy max %.1f, faulty min %.1f, margin %+.1f"
          % (hmax, fmin, fmin - hmax))
    if not fmin > hmax:
        raise SystemExit("accuracy gate: the network does not separate healthy from faulty rides")

    crc = model_crc(fw)
    pkg = os.path.join(ROOT, "hw", "xilinx", "rtl", "coproc", "rm_%s" % rm, "nn_weights_pkg.sv")
    model_name = os.path.relpath(qonnx_path, ROOT)
    write_pkg(pkg, rm, rm_id, crc, model_name, dims, latent_layer(dims), relu_after(dims), types)
    vec = os.path.join(ROOT, "hw", "sim", "coproc_rm", "vectors_%s.txt" % rm)
    rmx.write_vectors(vec, 0, [("D", feats, recon[:nd], score[:nd], None),
                              ("R", rfeat, recon[nd:nd + nr], score[nd:nd + nr], None)])
    idx = rmx.golden_index(len(windows))
    raw_d = rmx.check_golden(windows, feats, idx)
    fvec = os.path.join(ROOT, "hw", "sim", "coproc_rm", "fvectors_%s.txt" % rm)
    rmx.write_fvectors(fvec, [("D", raw_d, feats, score[:nd]), ("E", raw_e, feat_e, score[nd + nr:])])
    gh = os.path.join(AE_COMMON, "golden_rm_%s.h" % rm)
    rmx.write_golden_h(gh, "sw/host/nn_hls_export.py", rm, rm_id, crc, model_name,
                       [recon[i] for i in idx], [score[i] for i in idx])
    print("  RM_ID 0x%08X, CRC 0x%08X" % (rm_id, crc))
    print("  golden scores %s" % [int(score[i]) for i in idx])
    print("  wrote %s\n        %s\n        %s\n        %s" % (pkg, vec, fvec, gh))
    return fw, fin, fout


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--rm", default="h", help="RM name (default h)")
    ap.add_argument("--model", default="models/daeparam_fhi.pt",
                    help="float state dict, relative to --ref (or absolute)")
    ap.add_argument("--dims", default="21-32-2-32-21", help="layer widths (nn_arch.DAEArch)")
    ap.add_argument("--rm-id", type=lambda s: int(s, 0), default=None, help="RM_ID (default 0x4E4E00<letter>)")
    ap.add_argument("--w-bits", type=int, default=16, help="weight and bias width")
    ap.add_argument("--a-bits", type=int, default=16, help="hidden activation width")
    ap.add_argument("--reuse", default="21,32,32,32", help="hls4ml ReuseFactor per dense layer")
    ap.add_argument("--random", type=int, default=4096, help="random feature vectors for simulation")
    ap.add_argument("--ref", default=os.path.expanduser("~/maintenance_prediction"))
    ap.add_argument("--dataflow", action="store_true",
                    help="keep hls4ml's DATAFLOW pragma (layers overlap; more area)")
    ap.add_argument("--qonnx", help="Brevitas QONNX model (step 18) instead of the float --model")
    ap.add_argument("--golden", help="golden npz written with the QONNX model (default: next to it)")
    ap.add_argument("--synth", action="store_true", help="run Vitis HLS and copy the RTL into rm_<rm>/hls")
    ap.add_argument("--vitis-hls", default=VITIS_HLS)
    ap.add_argument("--feat", action="store_true",
                    help="only the HLS feature kernel (hls/feat/feat_top.cpp) into coproc/feat_hls")
    args = ap.parse_args()
    if args.feat:
        return feat_main(args)

    rm = args.rm.lower()
    rm_id = args.rm_id if args.rm_id is not None else 0x4E4E0000 | (ord(rm[0]) & 0xFF)
    build = os.path.join(HLS_DIR, "build", "rm_%s" % rm)
    rtl_dir = os.path.join(ROOT, "hw", "xilinx", "rtl", "coproc", "rm_%s" % rm, "hls")
    os.makedirs(build, exist_ok=True)

    sys.path.insert(0, HERE)
    from nn_arch import DAEArch, parse_dims, latent_layer, relu_after  # noqa: E402
    import nn_rm_export as rmx  # noqa: E402
    dims = parse_dims(args.dims)
    reuse = [int(v) for v in args.reuse.split(",")]
    if dims[0] != 21 or dims[-1] != 21 or len(reuse) != len(dims) - 1:
        raise SystemExit("21 features in and out, and one --reuse value per layer")
    if args.qonnx:
        if args.golden is not None:
            args.golden = os.path.abspath(args.golden)
        else:
            g = os.path.join(os.path.dirname(os.path.abspath(args.qonnx)),
                             os.path.basename(args.qonnx).replace("daeparam_fhi_", "golden_").replace(".qonnx", ".npz"))
            args.golden = g if os.path.exists(g) else None
        fw, fin, fout = qonnx_main(args, rm, rm_id, build, rtl_dir, dims, reuse)
        if args.synth:
            rpt, files = synth(build, fw, fin, fout, rtl_dir, args.vitis_hls)
            print("  Vitis HLS: C simulation matches; %d RTL files in %s" % (len(files), rtl_dir))
            lat = re.search(r"\+ Latency:.*?\|\s*(\d+)\|\s*(\d+)\|", rpt, re.S)
            tot = re.search(r"\|Total\s*\|\s*(\S+)\|\s*(\S+)\|\s*(\S+)\|\s*(\S+)\|", rpt)
            print("  HLS estimate: latency %s-%s cycles; BRAM18 %s, DSP %s, FF %s, LUT %s"
                  % (lat.groups() + tot.groups()))
        return

    model = args.model if os.path.isabs(args.model) or not os.path.exists(os.path.join(ROOT, args.model)) \
        else os.path.join(ROOT, args.model)

    os.chdir(args.ref)
    sys.path.insert(0, args.ref)
    import torch  # noqa: E402
    import hls4ml  # noqa: E402
    import scripts.export_weights_c as ref  # noqa: E402
    from lib.fixed_features import fixed_features  # noqa: E402

    net = DAEArch(dims)
    net.load_state_dict(torch.load(model, map_location="cpu"))
    net.eval()

    # Dataset and the hand-quantised network of the same model (RM A's rules), for comparison
    L, scales, feats, windows, tags = rmx.build_net(ref, model, dims)
    recon_i, _ = ref.int_forward(feats, L, scales)
    score_i = np.abs(rmx.trunc16(recon_i) - feats).sum(1)

    # hls4ml: convert, write the project, build its C model
    cfg, types, recon_f = hls_config(hls4ml, net, feats, dims, args.w_bits, args.a_bits, reuse)
    prj = os.path.join(build, "hls4ml")
    hm = hls4ml.converters.convert_from_pytorch_model(
        net, hls_config=cfg, backend="Vitis", io_type="io_parallel", part="xc7a100tcsg324-1",
        clock_period=20, project_name="nnh", output_dir=prj)
    hm.compile()
    fw = os.path.join(prj, "firmware")
    if not args.dataflow:
        # hls4ml offers only 'pipeline' or 'dataflow' for the top; one window at a
        # time needs neither, and the dataflow channels between the layers cost
        # thousands of LUT/FF. Without the pragma the layers run one after the
        # other. C semantics are unchanged (the C model above stays valid).
        p = os.path.join(fw, "nnh.cpp")
        src = open(p).read()
        if "#pragma HLS DATAFLOW" not in src:
            raise SystemExit("nnh.cpp: no DATAFLOW pragma to remove")
        open(p, "w").write(src.replace("    #pragma HLS DATAFLOW\n", ""))
    reuse_used = [int(m.group(1)) for m in re.finditer(r"reuse_factor = (\d+);", open(os.path.join(fw, "parameters.h")).read())]

    # Reference: nn_top() C model over dataset (D), random (R) and edge-window features (E)
    rng = np.random.default_rng(1)
    rfeat = rng.integers(-32768, 32768, size=(args.random, 21), dtype=np.int64)
    rfeat[: args.random // 4] //= 16  # a quarter in the dataset's range
    raw_e = rmx.edge_windows(np.random.default_rng(2), 64)
    feat_e = np.stack([rmx.trunc16(fixed_features(w)) for w in raw_e])
    allf = np.concatenate([feats, rfeat, feat_e])
    recon, score, fin, fout = run_c_model(build, fw, allf)
    nd, nr = len(feats), len(rfeat)

    # The g++ model must equal hls4ml's own C model (predict) on the dataset
    pred = np.asarray(hm.predict(np.ascontiguousarray(feats / 16384.0))).reshape(nd, 21)
    if not np.array_equal(np.round(pred * 16384).astype(np.int64), recon[:nd]):
        raise SystemExit("nn_top() C model differs from hls4ml's predict()")

    # Accuracy gate: the healthy/faulty separation of the float model must hold
    score_f = np.abs(np.round(recon_f * 16384) - feats).sum(1)
    print("RM %s: %s through hls4ml %s, dims %s" % (rm.upper(), args.model, hls4ml.__version__, dims))
    for t in types:
        print("  %-10s weight %-26s accum %-16s result %-30s reuse %d" % t)
    print("  reuse factors used by hls4ml: %s" % reuse_used)
    print("  per-ride mean score (Q2.14 units): healthy max, faulty min")
    sep = {}
    for name, s in (("float", score_f), ("int12 (RM A rules)", score_i), ("hls4ml (this RM)", score[:nd])):
        sep[name] = ride_separation(tags, s)
        print("    %-20s %9.1f %9.1f  %s" % ((name,) + sep[name] +
              ("SEPARATION HOLDS" if sep[name][1] > sep[name][0] else "NO SEPARATION",)))
    d = np.abs(score[:nd] - score_i)
    print("  score vs int12: mean |diff| %.1f (%.3f %%), max %d" % (d.mean(), 100 * d.mean() / score_i.mean(), d.max()))
    if not sep["hls4ml (this RM)"][1] > sep["hls4ml (this RM)"][0]:
        raise SystemExit("accuracy gate: the hls4ml network does not separate healthy from faulty rides")

    # Generated files
    crc = model_crc(fw)
    pkg = os.path.join(ROOT, "hw", "xilinx", "rtl", "coproc", "rm_%s" % rm, "nn_weights_pkg.sv")
    write_pkg(pkg, rm, rm_id, crc, args.model, dims, latent_layer(dims), relu_after(dims), types)
    vec = os.path.join(ROOT, "hw", "sim", "coproc_rm", "vectors_%s.txt" % rm)
    rmx.write_vectors(vec, 0, [("D", feats, recon[:nd], score[:nd], None),
                              ("R", rfeat, recon[nd:nd + nr], score[nd:nd + nr], None)])
    idx = rmx.golden_index(len(windows))
    raw_d = rmx.check_golden(windows, feats, idx)
    fvec = os.path.join(ROOT, "hw", "sim", "coproc_rm", "fvectors_%s.txt" % rm)
    rmx.write_fvectors(fvec, [("D", raw_d, feats, score[:nd]), ("E", raw_e, feat_e, score[nd + nr:])])
    gh = os.path.join(AE_COMMON, "golden_rm_%s.h" % rm)
    rmx.write_golden_h(gh, "sw/host/nn_hls_export.py", rm, rm_id, crc, args.model,
                       [recon[i] for i in idx], [score[i] for i in idx])
    print("  RM_ID 0x%08X, CRC 0x%08X" % (rm_id, crc))
    print("  golden scores %s" % [int(score[i]) for i in idx])
    print("  wrote %s\n        %s\n        %s\n        %s" % (pkg, vec, fvec, gh))

    if args.synth:
        rpt, files = synth(build, fw, fin, fout, rtl_dir, args.vitis_hls)
        print("  Vitis HLS: C simulation matches; %d RTL files in %s" % (len(files), rtl_dir))
        lat = re.search(r"\+ Latency:.*?\|\s*(\d+)\|\s*(\d+)\|", rpt, re.S)
        tot = re.search(r"\|Total\s*\|\s*(\S+)\|\s*(\S+)\|\s*(\S+)\|\s*(\S+)\|", rpt)
        print("  HLS estimate: latency %s-%s cycles; BRAM18 %s, DSP %s, FF %s, LUT %s"
              % (lat.groups() + tot.groups()))


if __name__ == "__main__":
    main()
