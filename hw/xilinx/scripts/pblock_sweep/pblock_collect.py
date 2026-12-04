#!/usr/bin/env python3
"""Pblock sweep: collect every run of build_pblock_sweep/runs into results.csv
(one row per run x configuration), board.csv (one row per board-tested run)
and results.json (both); copy the small reports to <dest>/<run>/.

    pblock_collect.py <sweep dir> <dest dir>
"""
import csv, json, re, shutil, statistics, sys
from pathlib import Path

CFG = {"impl_1": "Q", "impl_f": "F", "impl_grey": "grey"}


def kv(path):
    d = {}
    if path.exists():
        for line in path.read_text(errors="replace").splitlines():
            if "=" in line:
                k, v = line.split("=", 1)
                d[k.strip()] = v.strip()
    return d


def runme_stats(path):
    """Peak memory (MB) and route_design elapsed from a run's runme log."""
    if not path.exists():
        return {}
    t = path.read_text(errors="replace")
    peaks = [float(x) for x in re.findall(r"Memory \(MB\): peak = ([\d.]+)", t)]
    return {"peak_mem_mb": max(peaks) if peaks else ""}


def swaps(path):
    out = {}
    if not path.exists():
        return out
    for line in path.read_text(errors="replace").splitlines():
        m = re.search(r"rm_(\w)_partial\.bit host_s=([\d.]+).* in (\d+) ms \(([\d.]+) MB/s\)", line)
        if m:
            out.setdefault(m.group(1), []).append((float(m.group(3)), float(m.group(2)), float(m.group(4))))
    res = {}
    for rm, v in out.items():
        ms = [x[0] for x in v]
        res[f"swap_{rm}_ms_mean"] = round(statistics.mean(ms), 1)
        res[f"swap_{rm}_ms_sd"] = round(statistics.stdev(ms), 1) if len(ms) > 1 else 0
        res[f"swap_{rm}_host_s_mean"] = round(statistics.mean(x[1] for x in v), 3)
        res[f"swap_{rm}_mbps_mean"] = round(statistics.mean(x[2] for x in v), 2)
        res[f"swap_{rm}_n"] = len(v)
    return res


def main():
    sweep, dest = Path(sys.argv[1]), Path(sys.argv[2])
    dest.mkdir(parents=True, exist_ok=True)
    rows, boards = [], []
    for run in sorted((sweep / "runs").iterdir()):
        if not run.is_dir():
            continue
        r = kv(run / "result.txt")
        variant = re.sub(r"^nn_rp_pblock_xc7a100t_(.*)\.xdc$", r"\1", Path(r.get("pblock_xdc", "")).name)
        base = {
            "run": run.name, "variant": variant,
            "probe_mhz": 45 if "45mhz" in r.get("probe_xdc", "") else 40,
            "directive": r.get("directive", ""), "pr_verify": r.get("pr_verify", ""),
            "synth_rerun": r.get("synth_rerun", ""), "impl_wall_s": r.get("impl_wall_s", ""),
            "vivado_rc": r.get("vivado_rc", ""),
        }
        rd = dest / run.name
        rd.mkdir(exist_ok=True)
        for f in ["result.txt", "pr_verify.rpt"]:
            if (run / f).exists():
                shutil.copy(run / f, rd / f)
        for ir, cfg in CFG.items():
            d = run / ir
            m = kv(d / "metrics.txt")
            row = dict(base, config=cfg, status=r.get(f"status_{ir}", ""),
                       elapsed=r.get(f"elapsed_{ir}", ""))
            row.update({k: v for k, v in m.items() if k != "dcp"})
            parts = list(d.glob("*_partial.bit"))
            row["partial_bytes"] = parts[0].stat().st_size if parts else ""
            full = d / "simplyv.bit"
            row["full_bytes"] = full.stat().st_size if full.exists() else ""
            row.update(runme_stats(d / "runme.txt"))
            rows.append(row)
            if d.exists():
                (rd / ir).mkdir(exist_ok=True)
                for f in list(d.glob("metrics.txt")) + list(d.glob("m_*.rpt")):
                    shutil.copy(f, rd / ir / f.name)
        b = run / "board"
        if b.exists():
            br = {"run": run.name, "variant": variant}
            s = (b / "summary.log")
            if s.exists():
                txt = s.read_text(errors="replace")
                shutil.copy(s, rd / "board_summary.txt")
                br["program_ok"] = "End of startup status: HIGH" in txt
                br["ping_ok"] = " 0% packet loss" in txt
                m = re.search(r"campaign: (\d+) lines with PASS, (\d+) lines with a non-PASS", txt)
                if m:
                    br["campaign_pass_lines"], br["campaign_nonpass_lines"] = int(m.group(1)), int(m.group(2))
            # Count the checks in the campaign log itself, not the summary's non-PASS count.
            cl = b / "campaign" / "campaign.log"
            if cl.exists():
                toks = re.findall(r"ae_bench_\w+:(\w*)", cl.read_text(errors="replace"))
                br["campaign_pass_checks"] = toks.count("PASS")
                br["campaign_fail_checks"] = len(toks) - toks.count("PASS")
            br.update(swaps(b / "swaps.txt"))
            if (b / "swaps.txt").exists():
                shutil.copy(b / "swaps.txt", rd / "board_swaps.txt")
            rep = b / "campaign" / "report.csv"
            if rep.exists():
                shutil.copy(rep, rd / "campaign_report.csv")
                with rep.open() as fh:
                    for c in csv.DictReader(fh):
                        if c.get("rm") in ("Q", "F"):
                            br[f"cycles_{c['rm']}_{c['path']}_window"] = c["window"]
                            br[f"cycles_{c['rm']}_{c['path']}_inference"] = c["inference"]
                            br[f"runs_{c['rm']}_{c['path']}"] = c["runs"]
            boards.append(br)
    keys = sorted({k for r in rows for k in r}, key=lambda k: (k not in rows[0], k)) if rows else []
    with (dest / "results.csv").open("w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=keys)
        w.writeheader()
        w.writerows(rows)
    if boards:
        bk = sorted({k for r in boards for k in r}, key=lambda k: (k not in boards[0], k))
        with (dest / "board.csv").open("w", newline="") as fh:
            w = csv.DictWriter(fh, fieldnames=bk)
            w.writeheader()
            w.writerows(boards)
    for f in ["status.log", "tree.txt"]:
        if (sweep / f).exists():
            shutil.copy(sweep / f, dest / (Path(f).stem + ".txt"))
    (dest / "results.json").write_text(json.dumps({"rows": rows, "board": boards}, indent=1))
    print(f"{len(rows)} rows, {len(boards)} board runs -> {dest}")


if __name__ == "__main__":
    main()
