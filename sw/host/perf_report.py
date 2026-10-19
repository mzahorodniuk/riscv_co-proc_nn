#!/usr/bin/env python3
"""Speed-up of the step-18 co-processor RMs over the core alone, from a
campaign_perf.sh directory (<dir>/<core>/<rm>/<program>/run_NN.log).

    python3 sw/host/perf_report.py doc/figures/data/perf_qonnx \
        [--md report.md] [--csv report.csv] [--png speedup.png]

Baseline: ae_qonnx, the same Brevitas QONNX network (and the same feature
extraction) computed by the core alone, bit-exact with RMs F and Q. RMs A and H
(other networks) are measured against the same baseline for reference.
Per core, RM and path (APU custom-0 or NNCTL/AXI):
  inference   ae_coproc[_axi]: WRF2 x 11 + RUN + WAIT, from the CPU's features
  window      ae_feat[_axi]:   FCLR + FWIN + FFIN 1 + WAIT, from raw samples in NNMEM
  RM busy     coproc_bench[_axi]: the RM's own cycles per run (STAT)
  op          coproc_bench[_axi]: one INFO 1 through the path (APU instruction, or
              NNCTL: 2 stores + 1 load), cycles
and derived at 20 MHz: windows per second, the smallest real-time hop at 416 Hz
(the window must take less than hop sample periods of 48,077 cycles), and the
core's load at hop 1. Every number is the mean of N runs (each run already
averages 8 windows), with its sample standard deviation, min, max and the 95 %
confidence interval of the mean; a run counts only with RESULT: PASS.
"""
import argparse
import csv
import glob
import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from campaign_stats import parse_run, stats  # noqa: E402

CLK = 20e6
SAMPLE = CLK / 416            # cycles between sensor samples
CORES = [("cv32e40p", "CV32E40P"), ("ibex", "Ibex"), ("picorv32", "PicoRV32"), ("mbv", "MicroBlaze-V")]
RM_NAMES = {"a": "A (hand-written)", "h": "H (hls4ml, float)", "q": "Q (hls4ml, QONNX)", "f": "F (FINN, QONNX)"}


def metric(m, name):
    for k, v in m.items():
        if k == name or k.endswith(": " + name):
            return v
    for k, v in m.items():       # coproc_bench rows: "<APU|AXI>  <name> [cycles/op]"
        if name in k:
            return v
    return None


def runs(d, names):
    """{name: [values]} over the passing runs of one program, and (passed, total)"""
    out, ok, tot = {n: [] for n in names}, 0, 0
    for f in sorted(glob.glob(os.path.join(d, "run_*.log"))):
        m, result, _ = parse_run(f)
        tot += 1
        if result != "PASS":
            continue
        ok += 1
        for n in names:
            v = metric(m, n)
            if v is not None:
                out[n].append(v)
    return out, (ok, tot)


def st(v):
    return stats(v) if v else None


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("dir")
    ap.add_argument("--md")
    ap.add_argument("--csv")
    ap.add_argument("--png")
    a = ap.parse_args()

    rows, md, passed, total = [], [], 0, 0
    for core, cname in CORES:
        cdir = os.path.join(a.dir, core)
        if not os.path.isdir(cdir):
            continue
        cpu, (ok, n) = runs(os.path.join(cdir, "cpu", "ae_qonnx"),
                            ["inference [cycles]", "total per window [cycles]", "feature extraction [cycles]"])
        passed, total = passed + ok, total + n
        cpu_inf, cpu_win = st(cpu["inference [cycles]"]), st(cpu["total per window [cycles]"])
        if not cpu_inf:
            continue
        rows.append(dict(core=cname, rm="CPU", path="-", inference=cpu_inf["mean"], inference_sd=cpu_inf["std"],
                         window=cpu_win["mean"], window_sd=cpu_win["std"], runs=ok))
        for rm in "ahqf":
            for path, sfx in (("APU", ""), ("NNCTL", "_axi")):
                base = os.path.join(cdir, rm)
                if not os.path.isdir(os.path.join(base, "ae_feat" + sfx)):
                    continue
                inf, (o1, n1) = runs(os.path.join(base, "ae_coproc" + sfx), ["inference, co-processor [cycles]"])
                win, (o2, n2) = runs(os.path.join(base, "ae_feat" + sfx),
                                     ["window, co-processor [cycles]", "features, co-processor [cycles]"])
                op_name = "APU  INFO 1 (round trip" if path == "APU" else "AXI  INFO 1 (2 stores + load)"
                bench, (o3, n3) = runs(os.path.join(base, "coproc_bench" + sfx),
                                       ["RM busy per run (STAT) [cycles]", op_name])
                passed, total = passed + o1 + o2 + o3, total + n1 + n2 + n3
                si, sw = st(inf["inference, co-processor [cycles]"]), st(win["window, co-processor [cycles]"])
                if not si or not sw:
                    continue
                busy = st(bench["RM busy per run (STAT) [cycles]"])
                op = st(bench[op_name])
                rows.append(dict(
                    core=cname, rm=rm.upper(), path=path,
                    inference=si["mean"], inference_sd=si["std"], inference_ci=si["ci95"],
                    inference_speedup=cpu_inf["mean"] / si["mean"],
                    window=sw["mean"], window_sd=sw["std"], window_min=sw["min"], window_max=sw["max"],
                    window_ci=sw["ci95"], window_speedup=cpu_win["mean"] / sw["mean"],
                    rm_busy=busy["mean"] if busy else float("nan"),
                    op=op["mean"] if op else float("nan"),
                    windows_per_s=CLK / sw["mean"], cpu_windows_per_s=CLK / cpu_win["mean"],
                    min_hop=math.ceil(sw["mean"] / SAMPLE), cpu_min_hop=math.ceil(cpu_win["mean"] / SAMPLE),
                    load_hop1=100 * sw["mean"] / SAMPLE, cpu_load_hop1=100 * cpu_win["mean"] / SAMPLE,
                    runs=min(o1, o2)))

    # Markdown
    md.append("# Step 18 performance: co-processor vs the core alone\n")
    md.append("Baseline `ae_qonnx`: the same QONNX network and features on the core alone. "
              "Means over the passing runs (each run averages the 8 golden windows); 20 MHz.\n")
    md.append("Runs passing: %d of %d.\n" % (passed, total))
    md.append("| core | RM | path | inference cycles | speed-up | window cycles (sd) | speed-up | windows/s | "
              "smallest real-time hop | core load at hop 1 | RM busy | INFO op |")
    md.append("|---|---|---|---|---|---|---|---|---|---|---|---|")
    for r in rows:
        if r["rm"] == "CPU":
            md.append("| %s | CPU alone | – | %s | 1 | %s (%.1f) | 1 | %.0f | %d | %.0f %% | – | – |" % (
                r["core"], f"{r['inference']:,.0f}", f"{r['window']:,.0f}", r["window_sd"],
                CLK / r["window"], math.ceil(r["window"] / SAMPLE), 100 * r["window"] / SAMPLE))
            continue
        md.append("| %s | %s | %s | %s | **%.0fx** | %s (%.1f) | **%.0fx** | %s | %d | %.1f %% | %s | %s |" % (
            r["core"], RM_NAMES[r["rm"].lower()], r["path"], f"{r['inference']:,.0f}", r["inference_speedup"],
            f"{r['window']:,.0f}", r["window_sd"], r["window_speedup"], f"{r['windows_per_s']:,.0f}",
            r["min_hop"], r["load_hop1"],
            "–" if math.isnan(r["rm_busy"]) else f"{r['rm_busy']:,.0f}",
            "–" if math.isnan(r["op"]) else f"{r['op']:.1f}"))
    text = "\n".join(md) + "\n"
    if a.md:
        open(a.md, "w").write(text)
    sys.stdout.write(text)

    if a.csv:
        keys = sorted({k for r in rows for k in r})
        with open(a.csv, "w", newline="") as f:
            w = csv.DictWriter(f, fieldnames=keys)
            w.writeheader()
            w.writerows(rows)

    if a.png:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        sel = [r for r in rows if r["rm"] in ("F", "Q") and (r["path"] == "NNCTL" or r["core"] != "CV32E40P")]
        sel += [r for r in rows if r["rm"] in ("F", "Q") and r["core"] == "CV32E40P" and r["path"] == "APU"]
        labels = sorted({(r["core"], r["path"]) for r in sel}, key=lambda c: [n for _, n in CORES].index(c[0]) * 2 + (c[1] == "NNCTL"))
        fig, ax = plt.subplots(1, 2, figsize=(10, 3.6))
        for k, (key, title) in enumerate((("inference_speedup", "Inference (network + score)"),
                                          ("window_speedup", "Whole window (features + network)"))):
            for j, rm in enumerate("FQ"):
                vals = [next((r[key] for r in sel if (r["core"], r["path"]) == c and r["rm"] == rm), 0) for c in labels]
                xs = [i + (j - 0.5) * 0.38 for i in range(len(labels))]
                bars = ax[k].bar(xs, vals, 0.36, label="RM " + rm, color=("#7a4bb5" if rm == "F" else "#0d6b62"))
                for b, v in zip(bars, vals):
                    ax[k].text(b.get_x() + b.get_width() / 2, v, "%.0fx" % v, ha="center", va="bottom", fontsize=7)
            ax[k].set_xticks(range(len(labels)))
            ax[k].set_xticklabels(["%s\n%s" % c for c in labels], fontsize=7)
            ax[k].set_title(title, fontsize=9)
            ax[k].set_ylabel("speed-up over the core alone", fontsize=8)
            ax[k].grid(axis="y", alpha=0.3)
            ax[k].set_axisbelow(True)
        ax[0].legend(fontsize=8)
        fig.tight_layout()
        fig.savefig(a.png, dpi=150)
    return 0


if __name__ == "__main__":
    sys.exit(main())
