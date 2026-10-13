#!/usr/bin/env python3
"""Figures and tables of doc/STAGE2_RESULTS.md, from the raw board logs and
reports kept in doc/figures/data/ (see doc/STAGE2_RESULTS.md section "Method"
for how each was produced).

    ~/maintenance_prediction/.venv/bin/python sw/host/stage2_plots.py

Reads   doc/figures/data/*.log (UART logs with host time, swap logs)
        doc/figures/data/area.json (sw/host/stage2_collect.py)
        doc/figures/stage2_models.json (sw/host/nn_eval_models.py)
Writes  doc/figures/stage2_*.png and doc/figures/data/summary.json
"""
import json
import os
import re

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
import numpy as np  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
FIG = os.path.join(ROOT, "doc", "figures")
DATA = os.path.join(FIG, "data")

# Reference palette (dataviz skill), light mode, slots in fixed order.
# Colour follows the entity: RM A / B / C keep their slot in every figure.
C_A, C_B, C_C = "#2a78d6", "#eb6834", "#1baf7a"
C_4, C_5, C_6 = "#eda100", "#e87ba4", "#008300"
C_GREY = "#a3a29c"
SURFACE, INK, INK2, GRID = "#fcfcfb", "#0b0b0b", "#52514e", "#e4e3df"
RM_COLOR = {"A": C_A, "B": C_B, "C": C_C, "grey": C_GREY}

plt.rcParams.update({
    "figure.facecolor": SURFACE, "axes.facecolor": SURFACE, "savefig.facecolor": SURFACE,
    "axes.edgecolor": INK2, "axes.labelcolor": INK, "xtick.color": INK2, "ytick.color": INK2,
    "text.color": INK, "axes.grid": True, "grid.color": GRID, "grid.linewidth": 0.8,
    "axes.axisbelow": True, "axes.spines.top": False, "axes.spines.right": False,
    "font.size": 10, "axes.titlesize": 11, "axes.titleweight": "bold", "legend.frameon": False,
})


def lines(name):
    p = os.path.join(DATA, name)
    if not os.path.exists(p):
        return None
    out = []
    for l in open(p):
        m = re.match(r"(\d{13}) (.*)", l.rstrip("\n"))
        out.append((int(m.group(1)), m.group(2)) if m else (None, l.rstrip("\n")))
    return out


def ae_coproc(name):
    """Averages printed by ae_coproc / ae_coproc_axi."""
    L = lines(name)
    if L is None:
        return None
    t = "\n".join(x for _, x in L)
    g = lambda pat: int(re.search(pat, t).group(1)) if re.search(pat, t) else None  # noqa: E731
    return {
        "feature": g(r"feature extraction \(CPU\)\s*: (\d+)"),
        "inference": g(r"inference, co-processor\s*: (\d+)"),
        "rm_busy": g(r"RM busy (\d+)"),
        "cpu_infer": g(r"inference, CPU infer\(\)\s*: (\d+)"),
        "nnmem_feature": g(r"feature extraction \(CPU, window in NNMEM\) : (\d+)"),
        "nnmem_inference": g(r"inference \(11 stores \+ RUN \+ WAIT\)\s*: (\d+)"),
        "pass": "RESULT: PASS" in t,
        "rm": (re.search(r"RM ([ABC])[ :(]", t).group(1) if re.search(r"RM ([ABC])[ :(]", t) else None),
    }


def ae_opt(name):
    L = lines(name)
    if L is None:
        return None
    t = "\n".join(x for _, x in L)
    f = re.search(r"feature extraction : (\d+) cycles", t)
    i = re.search(r"inference          : (\d+) cycles", t)
    return {"feature": int(f.group(1)) if f else None, "inference": int(i.group(1)) if i else None,
            "text": t[-600:]}


def bench(name):
    L = lines(name)
    if L is None:
        return None
    rows = {}
    for _, x in L:
        m = re.match(r"(.+?)\s+(\d+)\.(\d\d) cycles/op", x)
        if m:
            rows[m.group(1).strip()] = int(m.group(2)) + int(m.group(3)) / 100
    return rows


def loop_log(name):
    """coproc_loop lines: (host ms, t, id, ok, bad, dec, norm, tmo, err)."""
    L = lines(name)
    if L is None:
        return None
    out = []
    for ms, x in L:
        m = re.match(r"t=(\d+) id=([0-9a-f]+) ok=(\d+) bad=(\d+) (?:dec|decoupled)=(\d+) (?:norm|no_rm)=(\d+) (?:tmo|timeout)=(\d+) err=(\d+)", x)
        if m and ms:
            out.append((ms,) + tuple(int(v, 16) if i == 1 else int(v) for i, v in enumerate(m.groups())))
    return out


def swap_log(name):
    """[SWAP] <ms> decouple|programmed|recoupled <partial> ..."""
    p = os.path.join(DATA, name)
    if not os.path.exists(p):
        return None
    ev = []
    for l in open(p):
        m = re.match(r"\[SWAP\] (\d+) (\w+) ?(\S*)(.*)", l.strip())
        if m:
            d = {"ms": int(m.group(1)), "event": m.group(2), "partial": m.group(3), "rest": m.group(4)}
            k = re.search(r"program_hw_devices (\d+) ms", l)
            if k:
                d["program_ms"] = int(k.group(1))
            k = re.search(r"decoupled for (\d+) ms", l)
            if k:
                d["decoupled_ms"] = int(k.group(1))
            k = re.search(r"(\d+) bytes", l)
            if k:
                d["bytes"] = int(k.group(1))
            k = re.search(r"TCK (\d+) Hz", l)
            if k:
                d["tck"] = int(k.group(1))
            ev.append(d)
    return ev


def rm_of_partial(p):
    for k in ("rm_a", "rm_b", "rm_c", "greybox"):
        if k in p:
            return {"rm_a": "A", "rm_b": "B", "rm_c": "C", "greybox": "grey"}[k]
    return "?"


def save(fig, name):
    fig.savefig(os.path.join(FIG, name), dpi=150, bbox_inches="tight")
    plt.close(fig)
    print("wrote", name)


# --------------------------------------------------------------------------
def fig_cycles(summ):
    """Cycles per window, feature extraction + inference, stacked."""
    rows = [("CPU only\n(ae_opt)", 103419, 63813),
            ("Stage 1\n(DDR3+cache)", 106203, 70566)]
    for key, label in (("arty_A_apu", "Stage 2 RM A\nAPU"), ("arty_B_apu", "RM B\nAPU"),
                       ("arty_C_apu", "RM C\nAPU"), ("arty_A_axi", "RM A\nAXI (CV32E40P)"),
                       ("ibex_cpu", "Ibex CPU only\n(ae_opt)"),
                       ("ibex_A_axi", "Ibex + RM A\nAXI"), ("nexys_A_apu", "RM A APU\n(Nexys 100T)")):
        r = summ["runs"].get(key)
        if r and r.get("feature"):
            rows.append((label, r["feature"], r["inference"]))
    summ["fig_cycles"] = rows
    fig, ax = plt.subplots(figsize=(10.2, 4.4))
    x = np.arange(len(rows))
    f = np.array([r[1] for r in rows]) / 1000
    i = np.array([r[2] for r in rows]) / 1000
    ax.bar(x, f, 0.62, color=C_A, label="feature extraction (CPU)", edgecolor=SURFACE, linewidth=1.5)
    ax.bar(x, i, 0.62, bottom=f, color=C_B, label="inference", edgecolor=SURFACE, linewidth=1.5)
    for k in range(len(rows)):
        ax.text(x[k], f[k] + i[k] + 3, "%.1fk" % (f[k] + i[k]), ha="center", va="bottom", fontsize=9, color=INK)
        if i[k] < 5:
            ax.text(x[k] + 0.34, f[k] + i[k] - 1, "inf. %d" % rows[k][2], ha="left", va="top", fontsize=7.5, color=INK2)
    ax.set_xticks(x)
    ax.set_xticklabels([r[0] for r in rows], fontsize=8)
    ax.set_ylabel("cycles per window (thousands, 20 MHz)")
    ax.set_ylim(0, max(f + i) * 1.15)
    ax.set_title("Cycles per window: inference leaves the critical path")
    ax.legend(loc="upper right", ncol=2)
    save(fig, "stage2_cycles.png")


def fig_access(summ):
    b1 = summ.get("bench_cv32e40p") or {}
    b2 = summ.get("bench_ibex") or {}
    keys = [k for k in b1 if not k.startswith("empty")]
    if not keys:
        return
    ops = [k for k in keys if "inference" not in k]
    inf = [k for k in keys if "inference" in k]
    fig, axs = plt.subplots(2, 1, figsize=(9.2, 6.4), gridspec_kw={"height_ratios": [len(ops), len(inf) + 0.6]})
    for ax, ks, unit in ((axs[0], ops, "cycles per access / op"), (axs[1], inf, "cycles per inference")):
        y = np.arange(len(ks))
        h = 0.38
        ax.barh(y - h / 2, [b1.get(k, 0) for k in ks], h, color=C_A, label="CV32E40P", edgecolor=SURFACE)
        if b2:
            ax.barh(y + h / 2, [b2.get(k, 0) for k in ks], h, color=C_C, label="Ibex (no APU)", edgecolor=SURFACE)
        xmax = max([b1.get(k, 0) for k in ks] + [b2.get(k, 0) for k in ks])
        for k, key in enumerate(ks):
            if key in b1:
                ax.text(b1[key] + xmax * 0.01, y[k] - h / 2, "%.1f" % b1[key], va="center", fontsize=8, color=INK)
            if b2 and key in b2:
                ax.text(b2[key] + xmax * 0.01, y[k] + h / 2, "%.1f" % b2[key], va="center", fontsize=8, color=INK)
        ax.set_yticks(y)
        ax.set_yticklabels(ks, fontsize=8.5)
        ax.invert_yaxis()
        ax.set_xlim(0, xmax * 1.12)
        ax.set_xlabel(unit + " (mcycle, loop overhead included)")
    axs[0].set_title("Cost of reaching the co-processor: APU instruction vs AXI loads/stores")
    axs[0].legend(loc="lower right", bbox_to_anchor=(1.0, 0.02))
    fig.tight_layout()
    save(fig, "stage2_access_cost.png")


def fig_swap(summ, loopname, swapname, out, title):
    L = loop_log(loopname)
    S = swap_log(swapname)
    if not L or not S:
        return
    t0 = L[0][0]
    t = np.array([(r[0] - t0) / 1000 for r in L])
    ok = np.array([r[3] for r in L])
    bad = np.array([r[4] for r in L])
    dec = np.array([r[5] for r in L])
    norm = np.array([r[6] for r in L])
    other = np.array([r[7] + r[8] for r in L])
    rmname = {0x4E4E0061: "A", 0x4E4E0062: "B", 0x4E4E0063: "C"}
    cols = [RM_COLOR.get(rmname.get(r[2], "grey"), C_GREY) for r in L]
    fig, (ax, ax2) = plt.subplots(2, 1, figsize=(9.2, 5.0), sharex=True, gridspec_kw={"height_ratios": [3, 2]})
    ax.bar(t, ok, width=0.85, color=cols, edgecolor=SURFACE, linewidth=0.5)
    ax2.bar(t, dec, width=0.85, color="#b85450", alpha=0.75, label="NN_ERR_DECOUPLED", edgecolor=SURFACE, linewidth=0.5)
    ax2.bar(t, norm, width=0.85, bottom=dec, color=C_GREY, label="NN_ERR_NO_RM (greybox)", edgecolor=SURFACE,
            linewidth=0.5)
    windows = []
    dec_ev = None
    for e in S:
        if e["event"] == "decouple":
            dec_ev = e
        if e["event"] == "recoupled" and dec_ev:
            a, b = (dec_ev["ms"] - t0) / 1000, (e["ms"] - t0) / 1000
            for x in (ax, ax2):
                x.axvspan(a, b, color="#b85450", alpha=0.15, lw=0)
            windows.append((a, b, rm_of_partial(e["partial"])))
    top = max(ok) * 1.22
    for a, b, r in windows:
        ax.text(b + 0.25, max(ok) * 1.06, "→ " + r, fontsize=9, color=INK, va="bottom")
    if windows:
        ax.set_xlim(max(0, windows[0][0] - 8), min(t[-1], windows[-1][1] + 8))
    ax.set_ylim(0, top)
    ax.set_ylabel("checked inferences / s")
    ax2.set_ylabel("error answers / s")
    ax2.set_xlabel("time (s, host clock); shaded: RP decoupled while the partial is loaded")
    ax.set_title(title)
    from matplotlib.patches import Patch
    hand = [Patch(color=C_A, label="RM A"), Patch(color=C_B, label="RM B"), Patch(color=C_C, label="RM C"),
            Patch(color=C_GREY, label="second that straddles a swap"),
            Patch(color="#b85450", alpha=0.75, label="NN_ERR_DECOUPLED"),
            Patch(color=C_GREY, label="NN_ERR_NO_RM (greybox)")]
    ax2.legend(handles=hand, loc="upper left", bbox_to_anchor=(0.12, 1.0), ncol=2, fontsize=8)
    summ.setdefault("swaps", {})[out] = {"bad_total": int(bad.sum()), "ok_total": int(ok.sum()),
                                         "err_other": int(other.sum()),
                                         "windows_s": [(round(a, 2), round(b, 2), r) for a, b, r in windows]}
    fig.tight_layout()
    save(fig, out)


def fig_load(summ):
    pts = []
    for name in sorted(os.listdir(DATA)):
        # CV32E40P builds (swap_s0_*, swap_arty_*, swap_nexys_*); Ibex's swaps load the same
        # partial size on the same Arty and are reported in the text
        if name.startswith("swap_") and name.endswith(".log") and "ibex" not in name:
            S = swap_log(name)
            tck = next((e["tck"] for e in S if "tck" in e), None)
            board = "Nexys A7-100T" if "nexys" in name else "Arty A7-35T"
            for e in S:
                if "program_ms" in e:
                    pts.append((board, tck, e["bytes"], e["program_ms"]))
    if not pts:
        return
    summ["load_points"] = pts
    fig, ax = plt.subplots(figsize=(6.4, 4.0))
    for board, col, mk in (("Arty A7-35T", C_A, "o"), ("Nexys A7-100T", C_C, "s")):
        P = [p for p in pts if p[0] == board]
        if not P:
            continue
        by = {}
        for _, tck, by_, ms in P:
            by.setdefault(tck, []).append(ms)
        xs = sorted(by)
        ax.plot([x / 1e6 for x in xs], [np.median(by[x]) for x in xs], color=col, lw=2, marker=mk, ms=8,
                label="%s, partial %s B" % (board, format(P[0][2], ",")))
        for x in xs:
            ax.scatter([x / 1e6] * len(by[x]), by[x], color=col, s=14, alpha=0.5, zorder=3)
            ax.text(x / 1e6 + 0.5, np.median(by[x]) + 40, "%d ms" % np.median(by[x]), ha="left", fontsize=8, color=INK)
    ax.set_xlabel("JTAG TCK (MHz)")
    ax.set_ylabel("program_hw_devices (ms)")
    ax.set_ylim(0, max(p[3] for p in pts) * 1.15)
    ax.set_title("Partial bitstream load time over JTAG")
    ax.legend(loc="upper right", fontsize=8.5)
    save(fig, "stage2_load_time.png")


def fig_models(summ):
    p = os.path.join(FIG, "stage2_models.json")
    if not os.path.exists(p):
        return
    M = json.load(open(p))
    fig, axs = plt.subplots(1, len(M), figsize=(9.2, 3.6), sharey=False)
    for ax, (name, r) in zip(axs, M.items()):
        h = np.array(r["ride_mean"]["healthy"]["int"])
        f = np.array(r["ride_mean"]["faulty"]["int"])
        ax.scatter(np.full(10, 0) + np.linspace(-0.12, 0.12, 10), h, s=30, color=RM_COLOR[name], label="healthy rides")
        ax.scatter(np.full(10, 1) + np.linspace(-0.12, 0.12, 10), f, s=30, facecolor=SURFACE, edgecolor=RM_COLOR[name],
                   linewidth=1.6, label="faulty rides")
        ax.axhspan(h.max(), f.min(), color=RM_COLOR[name], alpha=0.12, lw=0)
        ax.text(0.5, (h.max() + f.min()) / 2, "margin\n%+.0f%%" % (100 * r["margin_int_rel"]), ha="center",
                va="center", fontsize=8.5, color=INK)
        ax.set_xticks([0, 1])
        ax.set_xticklabels(["healthy", "faulty"])
        ax.set_xlim(-0.5, 1.5)
        ax.set_title("RM %s  %s\nAUC %.3f" % (name, "-".join(map(str, r["dims"])), r["auc_int"]), fontsize=9.5)
        if ax is axs[0]:
            ax.set_ylabel("mean score per ride (Q2.14)")
    fig.suptitle("What each RM detects: per-ride mean score, integer datapath (= hardware)", fontsize=11,
                 fontweight="bold", y=1.04)
    save(fig, "stage2_models.png")


def fig_area(summ):
    p = os.path.join(DATA, "area.json")
    if not os.path.exists(p):
        return
    A = json.load(open(p))
    rows = []
    for b in A:
        name = b["label"]
        s = b["summary"]
        hi = b["hier"]
        rp = hi.get("nn_rp_u", {}).get("lut", 0)
        shim = hi.get("nn_coproc_u", {}).get("lut", 0) - rp
        nnctl = hi.get("nnctl_u", {}).get("lut", 0) + hi.get("nn_arb_u", {}).get("lut", 0)
        nnmem = hi.get("nnmem_ctrl_u", {}).get("lut", 0)
        rest = s["lut"]["used"] - rp - shim - nnctl - nnmem
        rows.append((name, rest, nnmem, shim, nnctl, rp, s["lut"]["avail"]))
    summ["area_rows"] = rows
    fig, ax = plt.subplots(figsize=(9.2, 1.6 + 0.55 * len(rows)))
    y = np.arange(len(rows))
    parts = [("rest of the SoC (core, buses, debug, peripherals)", C_GREY), ("NNMEM controller", C_4),
             ("static shim", C_5), ("NNCTL + arbiter", C_6), ("RM A in the RP", C_A)]
    left = np.zeros(len(rows))
    for k, (lab, col) in enumerate(parts):
        v = np.array([r[1 + k] for r in rows], dtype=float)
        ax.barh(y, v, 0.55, left=left, color=col, label=lab, edgecolor=SURFACE, linewidth=1.5)
        left += v
    for k, r in enumerate(rows):
        ax.text(left[k] + 150, y[k], "%s / %s LUT (%.0f%%)" % (format(int(left[k]), ","), format(r[6], ","),
                100 * left[k] / r[6]), va="center", fontsize=8.5)
    ax.set_yticks(y)
    ax.set_yticklabels([r[0] for r in rows], fontsize=9)
    ax.invert_yaxis()
    ax.set_xlabel("LUTs")
    ax.set_xlim(0, max(left) * 1.35)
    ax.set_title("Where the LUTs go")
    ax.legend(loc="upper center", bbox_to_anchor=(0.5, -0.28), ncol=3, fontsize=8)
    save(fig, "stage2_area.png")


def fig_pblock(summ):
    """Pblock fill per RM (LUT and slice %), one group per build."""
    p = os.path.join(DATA, "area.json")
    if not os.path.exists(p):
        return
    A = json.load(open(p))
    runs = [("impl_1", "A"), ("impl_b", "B"), ("impl_c", "C")]
    fig, axs = plt.subplots(1, 2, figsize=(9.2, 3.4), sharey=True)
    for ax, key, what in ((axs[0], "lut", "LUTs"), (axs[1], "slice", "slices")):
        x = np.arange(len(A))
        w = 0.25
        for k, (run, rm) in enumerate(runs):
            v = [100 * b["pblock"][run][key]["used"] / b["pblock"][run][key]["avail"] if run in b["pblock"] else 0
                 for b in A]
            ax.bar(x + (k - 1) * w, v, w, color=RM_COLOR[rm], label="RM " + rm, edgecolor=SURFACE, linewidth=1.2)
            for i, val in enumerate(v):
                ax.text(x[i] + (k - 1) * w, val + 1.5, "%.0f" % val, ha="center", fontsize=7.5, color=INK)
        ax.set_xticks(x)
        ax.set_xticklabels(["%s\n(Pblock %s %s)" % (b["label"].replace(", ", "\n", 1).split("\n")[0] + "\n" +
                            b["label"].split(", ")[1], format(b["pblock"]["impl_1"][key]["avail"], ","), what)
                            for b in A], fontsize=7.5)
        ax.set_ylim(0, 110)
        ax.set_title("%s used in the Pblock (%%)" % what, fontsize=10)
    axs[0].legend(loc="upper right", fontsize=8, ncol=3)
    summ["pblock_fill"] = {b["label"]: {r: b["pblock"].get(run) for run, r in runs} for b in A}
    fig.tight_layout()
    save(fig, "stage2_pblock.png")


def main():
    summ = {"runs": {}}
    for key, name in (("arty_A_apu", "ae_coproc_arty_A.log"), ("arty_B_apu", "ae_coproc_arty_B.log"),
                      ("arty_C_apu", "ae_coproc_arty_C.log"), ("arty_A_axi", "ae_coproc_axi_arty_A.log"),
                      ("arty_C_axi", "ae_coproc_axi_arty_C.log"),
                      ("ibex_A_axi", "ae_coproc_axi_ibex_A.log"), ("ibex_C_axi", "ae_coproc_axi_ibex_C.log"),
                      ("nexys_A_apu", "ae_coproc_nexys_A.log"), ("nexys_C_apu", "ae_coproc_nexys_C.log"),
                      ("s0_A_apu", "ae_coproc_s0_A.log")):
        r = ae_coproc(name)
        if r:
            summ["runs"][key] = r
    r = ae_opt("ae_opt_ibex.log")
    if r:
        summ["runs"]["ibex_cpu"] = r
    summ["bench_cv32e40p"] = bench("coproc_bench_arty_A.log")
    summ["bench_ibex"] = bench("coproc_bench_axi_ibex_A.log")
    fig_cycles(summ)
    fig_access(summ)
    fig_swap(summ, "loop_arty.log", "swap_arty_30mhz.log", "stage2_swap_timeline.png",
             "Swap test on the Arty: A → C → B → greybox → A, CPU never reset")
    fig_swap(summ, "loop_ibex.log", "swap_ibex_30mhz.log", "stage2_swap_timeline_ibex.png",
             "Swap test on Ibex over AXI: A → C → B → greybox → A")
    fig_swap(summ, "loop_nexys.log", "swap_nexys_30mhz.log", "stage2_swap_timeline_nexys.png",
             "Swap test on the Nexys A7-100T: A → C → B → greybox → A")
    fig_load(summ)
    fig_models(summ)
    fig_area(summ)
    fig_pblock(summ)
    json.dump(summ, open(os.path.join(DATA, "summary.json"), "w"), indent=1, default=str)
    print("wrote data/summary.json")


if __name__ == "__main__":
    main()
