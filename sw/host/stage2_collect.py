#!/usr/bin/env python3
"""Area and timing of the kept Stage 2 builds, from Vivado's own reports.

    python3 sw/host/stage2_collect.py [label=]hw/xilinx/build_<x> [...] > out.json

Per build directory (as kept by the steps: post_impl.utilization.rpt,
*_timing_summary_routed.rpt, and for DFX builds pblock_utilization_*.rpt and
pr_verify.rpt, partial bitstreams under impl_*/):
  - device, whole-design LUT / FF / BRAM tiles / DSP / slices (placed report)
  - hierarchical rows of interest: nn_coproc_u, nn_rp_u, nnctl_u, nn_arb_u,
    nnmem_ctrl_u, nnmem_u, core
  - per run: WNS, TNS, WHS, THS, failing endpoints
  - partial bitstream sizes, pr_verify result
"""
import glob
import json
import os
import re
import sys

ROWS = ("nn_coproc_u", "nn_rp_u", "nnctl_u", "nn_arb_u", "nnmem_ctrl_u", "nnmem_u", "rv_socket_u", "core_u")


def num(s):
    return float(s) if "." in s else int(s)


def summary(path):
    """'Slice LUTs', 'Slice Registers', 'Block RAM Tile', 'DSPs', 'Slice' used/available."""
    out = {}
    if not os.path.exists(path):
        return out
    txt = open(path).read()
    m = re.search(r"\| Device\s*:\s*(\S+)", txt)
    if m:
        out["device"] = m.group(1)
    for key, pat in (("lut", r"\| Slice LUTs\*?\s*\|"), ("ff", r"\| Slice Registers\s*\|"),
                     ("bram", r"\| Block RAM Tile\s*\|"), ("dsp", r"\| DSPs\s*\|"), ("slice", r"\| Slice\s*\|")):
        m = re.search(pat + r"\s*([\d.]+)\s*\|\s*\d+\s*\|\s*\d+\s*\|\s*([\d.]+)\s*\|", txt)
        if m:
            out[key] = {"used": num(m.group(1)), "avail": num(m.group(2))}
    return out


def hier(path):
    """Rows of a hierarchical utilization report (columns found by header name,
    DFX reports add 'PR Attribute' and 'Total PPLOCs')."""
    out = {}
    if not os.path.exists(path):
        return out
    idx = None
    for line in open(path):
        cols = [c.strip() for c in line.split("|")]
        if len(cols) < 8:
            continue
        if cols[1] == "Instance":
            idx = {name: k for k, name in enumerate(cols)}
            continue
        if idx is None:
            continue
        inst = cols[1]
        if inst in ROWS and inst not in out:
            def v(name):
                m = re.match(r"([\d.]+)", cols[idx[name]]) if name in idx else None
                return num(m.group(1)) if m else 0
            out[inst] = {"module": cols[2], "lut": v("Total LUTs"), "ff": v("FFs"), "ramb36": v("RAMB36"),
                         "ramb18": v("RAMB18"), "dsp": v("DSP Blocks")}
    return out


def timing(path):
    txt = open(path).read()
    m = re.search(r"WNS\(ns\)\s+TNS\(ns\)\s+TNS Failing Endpoints\s+TNS Total Endpoints\s+WHS\(ns\)\s+THS\(ns\)\s+"
                  r"THS Failing Endpoints\s+THS Total Endpoints.*?\n\s*-+.*?\n\s*([-\d.]+)\s+([-\d.]+)\s+(\d+)\s+(\d+)\s+"
                  r"([-\d.]+)\s+([-\d.]+)\s+(\d+)\s+(\d+)", txt, re.S)
    if not m:
        return None
    g = m.groups()
    return {"wns": float(g[0]), "tns": float(g[1]), "setup_fail": int(g[2]),
            "whs": float(g[4]), "ths": float(g[5]), "hold_fail": int(g[6])}


def pblock(path):
    """Pblock utilization: LUT / FF / DSP used and available inside the Pblock."""
    out = {}
    if not os.path.exists(path):
        return out
    txt = open(path).read()
    for key, pat in (("lut", r"\| Slice LUTs\s*\|"), ("ff", r"\| Slice Registers\s*\|"),
                     ("dsp", r"\| DSPs\s*\|"), ("slice", r"\| Slice\s*\|")):
        # columns: Parent | Child | Non-Assigned | Used | Fixed | Prohibited | Available | Util%
        m = re.search(pat + r"\s*(\d+)\s*\|\s*(\d+)\s*\|\s*(\d+)\s*\|\s*(\d+)\s*\|\s*(\d+)\s*\|"
                      r"\s*(\d+)\s*\|\s*(\d+)\s*\|", txt)
        if m:
            out[key] = {"used": int(m.group(4)), "avail": int(m.group(7))}
    return out


def collect(d):
    res = {"dir": d}
    placed = glob.glob(os.path.join(d, "*utilization_placed.rpt"))
    res["summary"] = summary(placed[0]) if placed else {}
    res["hier"] = hier(os.path.join(d, "post_impl.utilization.rpt"))
    res["hier_runs"] = {os.path.basename(p)[len("hier_utilization_"):-4]: hier(p)
                        for p in sorted(glob.glob(os.path.join(d, "hier_utilization_*.rpt")))}
    res["timing"] = {}
    for t in sorted(glob.glob(os.path.join(d, "**", "*timing_summary_routed.rpt"), recursive=True)):
        run = os.path.basename(os.path.dirname(t))
        res["timing"][run if run != os.path.basename(d) else "impl_1"] = timing(t)
    res["pblock"] = {os.path.basename(p)[len("pblock_utilization_"):-4]: pblock(p)
                     for p in sorted(glob.glob(os.path.join(d, "pblock_utilization_*.rpt")))}
    res["partials"] = {os.path.basename(p): os.path.getsize(p)
                       for p in sorted(glob.glob(os.path.join(d, "**", "*partial.bit"), recursive=True))}
    pv = os.path.join(d, "pr_verify.rpt")
    if os.path.exists(pv):
        txt = open(pv).read()
        res["pr_verify"] = [l.strip() for l in txt.splitlines() if "compatible" in l.lower() or "Number of" in l][:12]
    return res


if __name__ == "__main__":
    out = []
    for a in sys.argv[1:]:
        label, _, d = a.rpartition("=")
        r = collect(d.rstrip("/"))
        r["label"] = label or os.path.basename(d.rstrip("/"))
        out.append(r)
    json.dump(out, sys.stdout, indent=1)
    print()
