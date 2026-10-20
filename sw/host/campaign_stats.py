#!/usr/bin/env python3
"""Statistics of a repeatability campaign (campaign_dram.sh; the co-processor
campaign of doc/REPEATABILITY.md was run with the since removed campaign_coproc.sh).

    python3 sw/host/campaign_stats.py <campaign dir> [--md out.md] [--csv out.csv]

Every <campaign dir>/<test>/run_NN.log is one run (UART log with host time, or a
Vivado log for the JTAG DDR3 test). From each run it takes:
  - the RESULT line (PASS / FAIL / DONE) and the number of windows with a mismatch;
  - every "label : <number> cycles|us|x" line, named after its section ("---"
    heading) when the program prints the same label in two sections;
  - every "label  <number> cycles/op|cycles/access" line (coproc_bench, mem_lat);
  - ddr_memtest's write and read+check cycles per region and its error count;
  - "scores matching : a / b" and the per-window min / max (ae_ride);
and, from <test>/swap.log and <test>/loop_feat.log, the partial load and decouple
times per swap and the monitor's ok / bad totals.

Per test: runs, pass rate; per metric: n, mean, sample std, min, max, median and
the 95% confidence interval of the mean (Student t, n-1 degrees of freedom).
"""
import argparse
import csv
import glob
import math
import os
import re
import statistics
import sys

# Two-sided 95% Student t quantiles, df = 1..30; 1.96 beyond
T95 = [12.706, 4.303, 3.182, 2.776, 2.571, 2.447, 2.365, 2.306, 2.262, 2.228,
       2.201, 2.179, 2.160, 2.145, 2.131, 2.120, 2.110, 2.101, 2.093, 2.086,
       2.080, 2.074, 2.069, 2.064, 2.060, 2.056, 2.052, 2.048, 2.045, 2.042]

RE_TS = re.compile(r"^\d{13} ")
RE_COLON = re.compile(r"^(.*?\S)\s*:\s*(-?[0-9]+(?:\.[0-9]+)?)\s*(cycles|us|x)\b")
RE_PER = re.compile(r"^(.*?\S)\s{2,}(-?[0-9]+(?:\.[0-9]+)?) (cycles/op|cycles/access)")
RE_MEMTEST = re.compile(r"write (\d+) cycles, read\+check (\d+) cycles")
RE_MATCH = re.compile(r"^(.*?\S)\s*:\s*(\d+) / (\d+)")
RE_RESULT = re.compile(r"RESULT: (?:DDR3 )?([A-Z]+)")
RE_MISMATCH = re.compile(r"mismatch=(\d+)")
RE_MINMAX = re.compile(r"\(min (\d+), max (\d+)")
RE_ERRORS = re.compile(r"DDR3 memtest (PASS|FAIL) \((\d+) errors\)")


def t95(n):
    df = n - 1
    if df < 1:
        return float("nan")
    return T95[df - 1] if df <= len(T95) else 1.96


def parse_run(path):
    """metric -> value, result, windows with a mismatch"""
    m, result, mism, section, region = {}, None, 0, "", 0
    for raw in open(path, errors="replace"):
        line = RE_TS.sub("", raw.rstrip("\r\n")).strip()
        if line.startswith("---"):
            section = line.strip("- ").split(",")[0]
            continue
        r = RE_RESULT.search(line)
        if r:
            result = r.group(1)
        x = RE_MISMATCH.search(line)
        if x and int(x.group(1)) != 0:
            mism += 1
        e = RE_ERRORS.search(line)
        if e:
            m["memtest errors"] = float(e.group(2))
            result = e.group(1)
        t = RE_MEMTEST.search(line)
        if t:
            region += 1
            m[f"region {region} write [cycles]"] = float(t.group(1))
            m[f"region {region} read+check [cycles]"] = float(t.group(2))
            continue
        c = RE_COLON.match(line)
        if c:
            key = f"{c.group(1)} [{c.group(3)}]"
            if key in m and section:
                key = f"{section}: {key}"
            m[key] = float(c.group(2))
            mm = RE_MINMAX.search(line)
            if mm:
                m[f"{c.group(1)}, min window [{c.group(3)}]"] = float(mm.group(1))
                m[f"{c.group(1)}, max window [{c.group(3)}]"] = float(mm.group(2))
            continue
        p = RE_PER.match(line)
        if p:
            m[f"{p.group(1)} [{p.group(3)}]"] = float(p.group(2))
            continue
        s = RE_MATCH.match(line)
        if s:
            m[f"{s.group(1)} [matching]"] = float(s.group(2))
            m[f"{s.group(1)} [total]"] = float(s.group(3))
    return m, result, mism


def parse_swap(d):
    """per-swap metrics from swap.log, totals from loop_feat.log"""
    m = {"partial load [ms]": [], "decoupled [ms]": []}
    for line in open(os.path.join(d, "swap.log"), errors="replace"):
        a = re.search(r"program_hw_devices (\d+) ms", line)
        if a:
            m["partial load [ms]"].append(float(a.group(1)))
        b = re.search(r"decoupled for (\d+) ms", line)
        if b:
            m["decoupled [ms]"].append(float(b.group(1)))
    loop = {}
    lf = os.path.join(d, "loop_feat.log")
    if os.path.exists(lf):
        per_s = []
        for line in open(lf, errors="replace"):
            line = RE_TS.sub("", line.strip())
            t = re.match(r"t=\d+ id=\w+ ok=(\d+) bad=(\d+)", line)
            if t:
                per_s.append(float(t.group(1)))
            dn = re.match(r"done: ok=(\d+) bad=(\d+)", line)
            if dn:
                loop = {"ok": int(dn.group(1)), "bad": int(dn.group(2))}
            r = RE_RESULT.search(line)
            if r:
                loop["result"] = r.group(1)
        m["windows checked per second"] = per_s
    return m, loop


def stats(v):
    n = len(v)
    mean = statistics.fmean(v)
    sd = statistics.stdev(v) if n > 1 else 0.0
    ci = t95(n) * sd / math.sqrt(n) if n > 1 else float("nan")
    return {"n": n, "mean": mean, "std": sd, "min": min(v), "max": max(v),
            "median": statistics.median(v), "ci95": ci}


def fmt(x):
    if isinstance(x, float) and math.isnan(x):
        return "-"
    if abs(x) >= 1000 or float(x).is_integer():
        return f"{x:,.0f}" if abs(x - round(x)) < 1e-9 else f"{x:,.1f}"
    return f"{x:.3g}" if abs(x) < 1 else f"{x:.2f}"


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("dir")
    ap.add_argument("--md")
    ap.add_argument("--csv")
    args = ap.parse_args()

    out, rows = [], []
    tests = sorted(d for d in os.listdir(args.dir) if os.path.isdir(os.path.join(args.dir, d)))
    for t in tests:
        d = os.path.join(args.dir, t)
        if os.path.exists(os.path.join(d, "swap.log")):
            m, loop = parse_swap(d)
            out.append(f"\n### {t}\n")
            out.append(f"Monitor: {loop.get('ok', '?'):,} windows checked, bad = {loop.get('bad', '?')}, "
                       f"RESULT: {loop.get('result', '?')}\n" if loop else "Monitor: no log\n")
            out.append("| metric | n | mean | std | min | max | median | 95% CI ± |")
            out.append("|---|---|---|---|---|---|---|---|")
            for k, v in m.items():
                if v:
                    s = stats(v)
                    out.append(f"| {k} | {s['n']} | {fmt(s['mean'])} | {fmt(s['std'])} | {fmt(s['min'])} | "
                               f"{fmt(s['max'])} | {fmt(s['median'])} | {fmt(s['ci95'])} |")
                    rows += [{"test": t, "run": i + 1, "metric": k, "value": x} for i, x in enumerate(v)]
            continue
        runs = sorted(glob.glob(os.path.join(d, "run_*.log")))
        if not runs:
            continue
        per_metric, results, mism_runs = {}, [], 0
        for i, r in enumerate(runs):
            m, res, mism = parse_run(r)
            results.append(res)
            mism_runs += mism > 0
            for k, v in m.items():
                per_metric.setdefault(k, []).append(v)
                rows.append({"test": t, "run": i + 1, "metric": k, "value": v})
            rows.append({"test": t, "run": i + 1, "metric": "result", "value": res})
        ok = sum(1 for r in results if r in ("PASS", "DONE"))
        out.append(f"\n### {t}\n")
        out.append(f"Runs: {len(runs)}; PASS/DONE: {ok}/{len(runs)}"
                   + (f"; other results: {sorted(set(str(r) for r in results if r not in ('PASS', 'DONE')))}" if ok < len(runs) else "")
                   + f"; runs with a mismatching window: {mism_runs}\n")
        if per_metric:
            out.append("| metric | n | mean | std | min | max | median | 95% CI ± |")
            out.append("|---|---|---|---|---|---|---|---|")
            for k, v in per_metric.items():
                s = stats(v)
                out.append(f"| {k} | {s['n']} | {fmt(s['mean'])} | {fmt(s['std'])} | {fmt(s['min'])} | "
                           f"{fmt(s['max'])} | {fmt(s['median'])} | {fmt(s['ci95'])} |")
    text = "\n".join(out) + "\n"
    if args.md:
        open(args.md, "w").write(text)
    else:
        sys.stdout.write(text)
    if args.csv:
        with open(args.csv, "w", newline="") as f:
            w = csv.DictWriter(f, fieldnames=["test", "run", "metric", "value"])
            w.writeheader()
            w.writerows(rows)


if __name__ == "__main__":
    main()
