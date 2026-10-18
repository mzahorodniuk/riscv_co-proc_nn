#!/usr/bin/env python3
"""Turn the FINN build of the step-18 network (hw/xilinx/finn/run.sh) into RM F.

Run with the reference's venv after the FINN build:

    hw/xilinx/finn/run.sh
    ~/maintenance_prediction/.venv/bin/python sw/host/nn_finn_export.py --rm f

FINN builds the network of the Brevitas QONNX model (sw/host/models/qonnx/) up
to the last layer's accumulators; its dataflow parent model must hold nothing
else than Mul(2^e) and Add(bias) after the partition, which the stream adapter
nn_finn/nn_top.sv applies:
    recon = sat16((acc + bias / 2^e) * 2^(e + 14))      (FLOOR for e + 14 < 0)

Checks (any failure stops the export):
  - the parent model is partition -> Mul -> Add, the Mul a power of two, every
    bias an integer number of accumulator units;
  - the stitched design simulated by FINN (build/out/rtlsim_out.npy, on every
    dataset and random vector of the golden npz) gives, through the formula
    above, exactly lib/qonnx_int.py's reconstruction;
  - the Verilog has no Xilinx primitives or IP (the RP must be plain RTL) and
    every $readmemh is inlined.

Writes:
  hw/xilinx/rtl/coproc/rm_<rm>/finn/finn_design.sv the FINN design (SystemVerilog: the
                                                   RTL thresholding), modules once, ROMs inlined
  hw/xilinx/rtl/coproc/rm_<rm>/nn_weights_pkg.sv   RM_ID, CRC, shape, stream
                                                   widths, output bias and shift
  hw/sim/coproc_rm/vectors_<rm>.txt, fvectors_<rm>.txt
  sw/SoC/examples/ae_common/golden_rm_<rm>.h
"""
import argparse
import glob
import os
import re
import sys
import zlib

import numpy as np
import onnx
from onnx import helper, numpy_helper

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
FINN_OUT = os.path.join(ROOT, "hw", "xilinx", "finn", "build", "out")
AE_COMMON = os.path.join(ROOT, "sw", "SoC", "examples", "ae_common")
QONNX = os.path.join(ROOT, "sw", "host", "models", "qonnx", "daeparam_fhi_w8a8.qonnx")
GOLDEN = os.path.join(ROOT, "sw", "host", "models", "qonnx", "golden_w8a8.npz")

FORBIDDEN = re.compile(r"\b(xpm_\w+|RAMB\d+\w*|DSP48\w*|BUFG\w*|IBUF\w*|OBUF\w*|FDRE|FDCE|LUT[1-6])\s*(#|\w+\s*\()")


def attrs(node):
    return {a.name: helper.get_attribute_value(a) for a in node.attribute}


def dtype_bits(name):
    """FINN DataType name -> (bits, signed)"""
    name = name.decode() if isinstance(name, bytes) else name
    m = re.fullmatch(r"(U?INT)(\d+)", name)
    if not m:
        raise SystemExit("unexpected stream data type %s" % name)
    return int(m.group(2)), m.group(1) == "INT"


def stream_end(node, side):
    """(elements per beat, bits, signed) of a dataflow node's input or output stream"""
    a = attrs(node)
    if node.op_type.startswith("StreamingFIFO"):
        return (int(a["folded_shape"][-1]),) + dtype_bits(a["dataType"])
    if node.op_type.startswith("MVAU"):
        return (int(a["SIMD"] if side == "in" else a["PE"]),) + \
            dtype_bits(a["inputDataType" if side == "in" else "outputDataType"])
    if node.op_type.startswith("Thresholding"):
        return (int(a["PE"]),) + dtype_bits(a["inputDataType" if side == "in" else "outputDataType"])
    raise SystemExit("unexpected first/last dataflow node %s" % node.op_type)


def parent_tail(path):
    """Mul exponent and integer bias codes after the dataflow partition"""
    m = onnx.load(path)
    init = {i.name: numpy_helper.to_array(i) for i in m.graph.initializer}
    ops = [n.op_type for n in m.graph.node]
    if ops != ["StreamingDataflowPartition", "Mul", "Add"]:
        raise SystemExit("dataflow parent is %s, expected partition, Mul, Add" % ops)
    mul, add = m.graph.node[1], m.graph.node[2]
    s = float(np.asarray(init[mul.input[1]]).reshape(-1)[0])
    e = np.log2(s)
    if init[mul.input[1]].size != 1 or e != round(e):
        raise SystemExit("output Mul %r is not one power of two" % s)
    e = int(round(e))
    b = np.asarray(init[add.input[1]], dtype=np.float64).reshape(-1) / 2.0 ** e
    if not np.array_equal(b, np.round(b)):
        raise SystemExit("output bias is not an integer number of accumulator units")
    return e, np.round(b).astype(np.int64)


def apply_tail(acc, e, bias):
    """recon = sat16((acc + bias) * 2^(e + 14)), floor"""
    v = np.asarray(acc, dtype=np.int64) + bias[None, :]
    sh = e + 14
    v = (v << sh) if sh >= 0 else (v >> -sh)
    return np.clip(v, -32768, 32767)


def _dat_words(path):
    return [w for w in open(path).read().split() if not w.startswith("//")]


def inline_readmem(src):
    """Make the design read no file, in Vivado's DFX runs or in Verilator:
      - HLS ROMs: $readmemh("<abs path>.dat", rom0) -> one assignment per word;
      - RTL thresholding: $readmemh($sformatf("%sthreshs_%0d_%0d.dat",
        THRESHOLDS_PATH, pe, stage), Threshs) -> one generate block per
        (layer, pe, stage) with its thresholds, selected by THRESHOLDS_PATH, which
        becomes the layer's name instead of an absolute build path."""
    def rom(m):
        words = _dat_words(m.group(1))
        return "begin\n" + "\n".join("    %s[%d] = 'h%s;" % (m.group(2), i, w) for i, w in enumerate(words)) + "\n  end"
    src = re.sub(r'\$readmemh\(\s*"(/[^"]+\.dat)"\s*,\s*(\w+)\s*\);', rom, src)

    paths = sorted(set(re.findall(r'\.THRESHOLDS_PATH\("(/[^"]+)"\)', src)))
    blocks = []
    for p in paths:
        name = os.path.basename(p)
        for f in sorted(glob.glob(p + "threshs_*_*.dat")):
            pe, stage = map(int, re.search(r"threshs_(\d+)_(\d+)\.dat$", f).groups())
            words = _dat_words(f)
            blocks.append(
                '\t\t\t\tif (THRESHOLDS_PATH == "%s" && pe == %d && stage == %d) begin\n'
                '\t\t\t\t\tinitial begin\n%s\n\t\t\t\t\tend\n\t\t\t\tend'
                % (name, pe, stage, "\n".join("\t\t\t\t\t\tThreshs[%d] = 'h%s;" % (i, w)
                                               for i, w in enumerate(words))))
        src = src.replace('"%s"' % p, '"%s"' % name)
    thr = re.compile(r'if\(THRESHOLDS_PATH != ""\) begin\s*initial\s+\$readmemh\(\$sformatf\('
                     r'"%sthreshs_%0d_%0d\.dat", THRESHOLDS_PATH, pe, stage\), Threshs\);\s*end')
    if paths:
        src, n = thr.subn(lambda m: "\n".join(blocks), src)
        if n == 0:
            raise SystemExit("thresholding memory initialisation not found")
    return src


def dedup_modules(src):
    """FINN's single source file repeats modules copied from several IP
    directories (thresholding, Q_srl, ...); keep the first copy of each, and
    stop if two copies differ."""
    parts = re.split(r'(?m)^(?=[ \t]*module\s+\w+)', src)
    seen, out = {}, [parts[0]]
    for part in parts[1:]:
        name = re.match(r'\s*module\s+(\w+)', part).group(1)
        end = re.search(r"endmodule(\s*:\s*\w+)?", part).end()
        body, rest = part[:end], part[end:]
        if name in seen:
            if re.sub(r"\s+", "", seen[name]) != re.sub(r"\s+", "", body):
                raise SystemExit("module %s defined twice, differently" % name)
            out.append(rest)
            continue
        seen[name] = body
        out.append(body + rest)
    return "".join(out), len(seen)


def write_pkg(path, rm, rm_id, crc, model, dims, lat_layer, relu, stream, e, bias, layers):
    in_simd, in_bits, out_pe, out_bits = stream
    n_layers = len(dims) - 1
    w = lambda bits, n: ((bits * n + 7) // 8) * 8  # AXI-Stream tdata, whole bytes
    lines = [
        "// Generated by sw/host/nn_finn_export.py -- do not edit.",
        "// Reconfigurable Module %s: %s through FINN (finn/finn_design.v, adapter nn_finn/nn_top.sv)" % (rm.upper(), model),
        "//   " + "\n//   ".join(layers),
        "",
        "package nn_weights_pkg;",
        "",
        "  localparam logic [31:0] RM_ID      = 32'h%08X;" % rm_id,
        "  localparam logic [31:0] WEIGHT_CRC = 32'h%08X;  // CRC-32 of the FINN design (weights, thresholds)" % crc,
        "",
        "  localparam int unsigned N_MAC     = 0;  // not a lane datapath",
        "  localparam int unsigned N_LAYERS  = %d;" % n_layers,
        "  localparam int unsigned MAX_W     = %d;  // widest layer" % max(dims),
        "  localparam int unsigned LAT_LAYER = %d;  // layer whose output is the latent" % lat_layer,
        "  localparam int unsigned N_LAT     = 0;  // latent not readable (inside the FINN design)",
        "",
        "  localparam int unsigned LAYER_N_IN  [N_LAYERS] = '{%s};" % ", ".join(str(d) for d in dims[:-1]),
        "  localparam int unsigned LAYER_N_OUT [N_LAYERS] = '{%s};" % ", ".join(str(d) for d in dims[1:]),
        "  localparam bit          LAYER_RELU  [N_LAYERS] = '{%s};" % ", ".join("1'b%d" % int(r) for r in relu),
        "",
        "  // FINN streams: %d x INT%d features per input beat, %d x INT%d accumulators per output beat"
        % (in_simd, in_bits, out_pe, out_bits),
        "  localparam int unsigned FINN_IN_SIMD   = %d;" % in_simd,
        "  localparam int unsigned FINN_IN_W      = %d;" % w(in_bits, in_simd),
        "  localparam int unsigned FINN_OUT_PE    = %d;" % out_pe,
        "  localparam int unsigned FINN_OUT_EW    = %d;" % out_bits,
        "  localparam int unsigned FINN_OUT_W     = %d;" % w(out_bits, out_pe),
        "  // recon = sat16((acc + FINN_OUT_BIAS) * 2^FINN_OUT_SHIFT): the Mul 2^%d and Add left" % e,
        "  // after FINN's dataflow partition, into Q2.14",
        "  localparam int          FINN_OUT_SHIFT = %d;" % (e + 14),
        "  localparam logic signed [31:0] FINN_OUT_BIAS [%d] = '{" % len(bias),
        "      " + ",\n      ".join(", ".join("%d" % v for v in bias[i:i + 7]) for i in range(0, len(bias), 7)),
        "  };",
        "",
        "endpackage",
        "",
    ]
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w").write("\n".join(lines))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--rm", default="f", help="RM name (default f)")
    ap.add_argument("--finn-out", default=FINN_OUT, help="build/out of hw/xilinx/finn/build.py")
    ap.add_argument("--qonnx", default=QONNX)
    ap.add_argument("--golden", default=GOLDEN)
    ap.add_argument("--rm-id", type=lambda s: int(s, 0), default=None, help="RM_ID (default 0x4E4E00<letter>)")
    ap.add_argument("--random", type=int, default=4096, help="random feature vectors for simulation")
    ap.add_argument("--ref", default=os.path.expanduser("~/maintenance_prediction"))
    args = ap.parse_args()

    rm = args.rm.lower()
    rm_id = args.rm_id if args.rm_id is not None else 0x4E4E0000 | (ord(rm[0]) & 0xFF)
    rm_dir = os.path.join(ROOT, "hw", "xilinx", "rtl", "coproc", "rm_%s" % rm)
    out = os.path.abspath(args.finn_out)
    qonnx_path, golden_path = os.path.abspath(args.qonnx), os.path.abspath(args.golden)

    sys.path.insert(0, HERE)
    import nn_rm_export as rmx  # noqa: E402
    from nn_arch import latent_layer, relu_after  # noqa: E402
    os.chdir(args.ref)
    sys.path.insert(0, args.ref)
    import scripts.export_weights_c as ref  # noqa: E402
    from lib.fixed_features import fixed_features, to_fixed  # noqa: E402
    from lib.qonnx_int import QonnxInt, score as int_score  # noqa: E402

    # What FINN left outside the partition, and its stream ends
    e, bias = parent_tail(os.path.join(out, "parent.onnx"))
    df = onnx.load(os.path.join(out, "dataflow.onnx"))
    nodes = list(df.graph.node)
    in_simd, in_bits, in_signed = stream_end(nodes[0], "in")
    out_pe, out_bits, out_signed = stream_end(nodes[-1], "out")
    if not (in_signed and out_signed and in_bits == 16 and 21 % in_simd == 0 and 21 % out_pe == 0):
        raise SystemExit("unexpected streams: in %d x %s%d, out %d x %s%d" % (
            in_simd, "INT" if in_signed else "UINT", in_bits, out_pe, "INT" if out_signed else "UINT", out_bits))
    layers = []
    for n in nodes:
        a = attrs(n)
        if n.op_type.startswith("MVAU"):
            layers.append("%s: %d -> %d, SIMD %d, PE %d, %s x %s -> %s" % (
                n.name, a["MW"], a["MH"], a["SIMD"], a["PE"], a["inputDataType"].decode(),
                a["weightDataType"].decode(), a["outputDataType"].decode()))
        elif n.op_type.startswith("Thresholding"):
            layers.append("%s: %d channels, PE %d, %d steps, %s -> %s" % (
                n.name, a["NumChannels"], a["PE"], a["numSteps"], a["inputDataType"].decode(),
                a["outputDataType"].decode()))

    # The stitched design (FINN's rtlsim) against the integer reference
    qref = QonnxInt(qonnx_path)
    golden = np.load(golden_path)
    x = np.load(os.path.join(out, "rtlsim_in.npy"))
    acc = np.load(os.path.join(out, "rtlsim_out.npy")).astype(np.int64)
    if not np.array_equal(x, np.concatenate([golden["feats"], golden["rfeats"]])):
        raise SystemExit("rtlsim inputs are not the golden vectors (rebuild FINN)")
    want = qref.forward(x)
    got = apply_tail(acc, e, bias)
    bad = (got != want).any(1)
    if bad.any():
        i = int(np.argmax(bad))
        raise SystemExit("FINN rtlsim differs from lib/qonnx_int.py on %d of %d vectors (first %d: %s vs %s)"
                         % (int(bad.sum()), len(x), i, got[i].tolist(), want[i].tolist()))

    # The Verilog for the RP
    src = open(os.path.join(out, "finn_design.v")).read()
    src, n_mod = dedup_modules(src)
    src = inline_readmem(src)
    if "$readmem" in src:
        raise SystemExit("finn_design.v: a $readmem was not inlined")
    hit = FORBIDDEN.search(src)
    if hit:
        raise SystemExit("finn_design.v instantiates %s: not plain RTL" % hit.group(1))
    inc = re.findall(r'`include\s+"([^"]+)"', src)
    os.makedirs(os.path.join(rm_dir, "finn"), exist_ok=True)
    for f in glob.glob(os.path.join(rm_dir, "finn", "*")):
        os.remove(f)
    for h in inc:          # headers (FINN's Verilator-compatible AXI-Stream infrastructure)
        src = src.replace('`include "%s"' % h, "// `include \"%s\" (inlined)\n" % h +
                          open(os.path.join(out, os.path.basename(h))).read())
    banner = ("// Generated by sw/host/nn_finn_export.py from FINN's stitched design\n"
              "// (hw/xilinx/finn/build.py, %s) -- do not edit.\n" % os.path.relpath(qonnx_path, ROOT))
    open(os.path.join(rm_dir, "finn", "finn_design.sv"), "w").write(banner + src)
    crc = zlib.crc32(src.encode()) & 0xFFFFFFFF

    # Vectors: dataset (D), random (R), edge windows (E), all from the integer reference
    windows, tags = ref._all_windows()
    feats = np.stack([fixed_features(to_fixed(w)) for w in windows]).astype(np.int64)
    if not np.array_equal(golden["feats"], feats):
        raise SystemExit("dataset features differ from %s" % golden_path)
    rfeat = golden["rfeats"][: args.random]
    raw_e = rmx.edge_windows(np.random.default_rng(2), 64)
    feat_e = np.stack([rmx.trunc16(fixed_features(w)) for w in raw_e])
    rec_d, rec_r, rec_e = qref.forward(feats), qref.forward(rfeat), qref.forward(feat_e)
    sc_d, sc_r, sc_e = int_score(rec_d, feats), int_score(rec_r, rfeat), int_score(rec_e, feat_e)

    dims = [21, 32, 2, 32, 21]
    pkg = os.path.join(rm_dir, "nn_weights_pkg.sv")
    model_name = os.path.relpath(qonnx_path, ROOT)
    write_pkg(pkg, rm, rm_id, crc, model_name, dims, latent_layer(dims), relu_after(dims),
              (in_simd, in_bits, out_pe, out_bits), e, bias, layers)
    vec = os.path.join(ROOT, "hw", "sim", "coproc_rm", "vectors_%s.txt" % rm)
    rmx.write_vectors(vec, 0, [("D", feats, rec_d, sc_d, None), ("R", rfeat, rec_r, sc_r, None)])
    idx = rmx.golden_index(len(windows))
    raw_d = rmx.check_golden(windows, feats, idx)
    fvec = os.path.join(ROOT, "hw", "sim", "coproc_rm", "fvectors_%s.txt" % rm)
    rmx.write_fvectors(fvec, [("D", raw_d, feats, sc_d), ("E", raw_e, feat_e, sc_e)])
    gh = os.path.join(AE_COMMON, "golden_rm_%s.h" % rm)
    rmx.write_golden_h(gh, "sw/host/nn_finn_export.py", rm, rm_id, crc, model_name,
                       [rec_d[i] for i in idx], [sc_d[i] for i in idx])

    hmax = max(sc_d[(tags[:, 0] == 0) & (tags[:, 1] == n)].mean() for n in range(1, 11))
    fmin = min(sc_d[(tags[:, 0] == 1) & (tags[:, 1] == n)].mean() for n in range(1, 11))
    print("RM %s: %s through FINN" % (rm.upper(), model_name))
    for l in layers:
        print("  " + l)
    print("  streams: in %d x INT%d per beat, out %d x INT%d; output Mul 2^%d, bias |b| <= %d"
          % (in_simd, in_bits, out_pe, out_bits, e, int(np.abs(bias).max())))
    print("  FINN rtlsim == lib/qonnx_int.py on %d vectors; %d modules" % (len(x), n_mod))
    print("  per-ride mean score (Q2.14 units): healthy max %.1f, faulty min %.1f, margin %+.1f"
          % (hmax, fmin, fmin - hmax))
    print("  RM_ID 0x%08X, CRC 0x%08X" % (rm_id, crc))
    print("  golden scores %s" % [int(sc_d[i]) for i in idx])
    print("  wrote %s\n        %s\n        %s\n        %s\n        %s"
          % (os.path.join(rm_dir, "finn", "finn_design.sv"), pkg, vec, fvec, gh))


if __name__ == "__main__":
    main()
