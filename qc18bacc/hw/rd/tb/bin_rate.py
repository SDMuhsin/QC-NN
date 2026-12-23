#!/usr/bin/env python3
"""Calibrate the cycle model of the binary layer engine (compile/binrate.py) on some PE counts and validate it on HELD-OUT PE counts (bench intervals of bin_rate.sh).

    python3 qc18bacc/hw/rd/tb/bin_rate.py RUN/best.pt --picks            specs for bin_rate.sh: CAL = calibration PE counts (rdpipe's n and the maximum of every layer), HOLD = held-out PE counts
    python3 qc18bacc/hw/rd/tb/bin_rate.py RUN/best.pt --report DIR ...   per run directory (bin_rate.sh output): role, bench interval, model, error; exit status 1 on a mismatch or an error above --tol

The engine interval is data independent (a pixel every `period` cycles, no bubble), so a held-out set of IMAGES says nothing: the model has two kinds of terms and both are tested over PE counts.
  period  = most code rows of a PE (structural: the work split binrate.plan, no fitted constant)  -> PE-limited runs
  floor   = window former row period  S Win NB + A NB + B  with (A, B) per window class (K, S) -> window-limited runs (the interval is Hout x floor)
  cycles  = Hout x max(Wout x period, floor)
Calibration: (A, B) of every class is FITTED here (least squares) from the window-limited runs of the calibration PE counts only; the model is then evaluated with the fitted (A, B) on the
held-out PE counts (PE-limited, knee and window-limited points).  The fitted pairs are printed against binrate.ROW_START (they must agree: that table is the committed calibration).
The bench interval of a run = the image intervals of its log (all equal after the first image).
"""
import argparse
import os
import re
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.abspath(os.path.join(HERE, "..", "..", "..", "..")))

from qc18bacc.compile import binrate as B  # noqa: E402
from qc18bacc.compile import program as P  # noqa: E402
from qc18bacc.compile import rdpipe as RP  # noqa: E402

T_TARGET = 3628


def binary_passes(prog):
    return [p for p in prog.passes if p.k and p.kind != "stem" and p.inb == 1]


def cal_counts(p):
    """calibration PE counts of pass p: rdpipe's at T 3,628 and the maximum (the window-limited point)."""
    return {RP.Layer(p, None, None).n_for(T_TARGET), B.max_pes(p)}


def picks(prog):
    """(calibration specs, held-out specs): held out = the largest PE count below the maximum, the first PE-limited count above the knee, the middle PE count."""
    cal, hold = [], []
    for p in binary_passes(prog):
        mx, f = B.max_pes(p), B.row_floor(p)
        c = cal_counts(p)
        ok = []
        for n in range(1, mx + 1):
            try:
                ok.append((n, B.plan_of(p, n).period * p.Wout))
            except (AssertionError, ValueError):
                pass
        below = [n for n, v in ok if v < f and n < mx]
        above = [n for n, v in ok if v >= f]
        ns = ([max(below)] if below else []) + [max(above) if above else mx, ok[len(ok) // 2][0]]
        cal += [f"{p.name}:{n}" for n in sorted(c)]
        hold += [f"{p.name}:{n}" for n in sorted(set(ns) - c)]
    return cal, hold


def fit_rows(prog, runs):
    """least-squares (A, B) per window class (K, S) from the window-limited calibration runs: floor_obs = bench / Hout = S Win NB + A NB + B."""
    byname = {p.name: p for p in binary_passes(prog)}
    eq = {}
    for name, n, bench in runs:
        p = byname[name]
        if bench / p.Hout > p.Wout * B.plan_of(p, n).period + 1e-9:       # window-limited: the row period is the floor
            nb = p.cin // 32
            eq.setdefault((p.k, p.stride), []).append((nb, bench / p.Hout - p.stride * p.Win * nb))
    fit = {}
    for cls, rows in eq.items():
        a = np.array([[nb, 1.0] for nb, _ in rows])
        y = np.array([v for _, v in rows])
        sol = np.linalg.lstsq(a, y, rcond=None)[0]
        fit[cls] = (float(sol[0]), float(sol[1]), len(rows), len({nb for nb, _ in rows}))
    return fit


def model(p, n, ab):
    nb = p.cin // 32
    floor = p.stride * p.Win * nb + ab[0] * nb + ab[1]
    return p.Hout * max(p.Wout * B.plan_of(p, n).period, floor)


def load(prog, dirs):
    byname = {p.name: p for p in binary_passes(prog)}
    out = []
    for d in dirs:
        m = re.match(r"(b\d)_(c1|c2|sc)_n(\d+)_(\d+)-(\d+)$", os.path.basename(d.rstrip("/")))
        p = byname[f"{m[1]}.{m[2]}"]
        n = int(re.search(r"-GNPE=(\d+)", open(os.path.join(d, "gen.txt")).read())[1])
        log = open(os.path.join(d, "run.log")).read()
        ivl = {int(v) for v in re.findall(r"interval to image \d+: (\d+)", log)}
        assert len(ivl) == 1, f"{d}: image intervals {sorted(ivl)}"
        out.append((os.path.basename(d.rstrip("/")), p, n, ivl.pop(), int(re.search(r"mismatches (\d+)", log)[1])))
    return out


def report(prog, dirs, tol):
    runs = load(prog, dirs)
    cal = [(p.name, n, b) for _, p, n, b, _ in runs if n in cal_counts(p)]
    fit = fit_rows(prog, cal)
    print("fitted window row terms (A, B) from the window-limited calibration runs vs binrate.ROW_START (committed):")
    for cls, (a, b, k, nbs) in sorted(fit.items()):
        print(f"  K {cls[0]} S {cls[1]}: fitted A {a:.2f} B {b:.2f} ({k} runs, {nbs} distinct NB) | committed {B.ROW_START[cls]}")
    bad = sum(abs(fit[c][0] - B.ROW_START[c][0]) > 0.5 or abs(fit[c][1] - B.ROW_START[c][1]) > 0.5 for c in fit)
    print(f"{'run':24} {'role':5} {'npe':>3} {'period':>6} {'floor':>5} {'bench':>6} {'model':>6} {'err %':>7} {'mismatches':>10}")
    worst = {"CAL": 0.0, "HOLD": 0.0}
    cnt = {"CAL": 0, "HOLD": 0}
    for name, p, n, bench, mism in runs:
        role = "CAL" if n in cal_counts(p) else "HOLD"
        cls = (p.k, p.stride)
        ab = fit[cls][:2] if cls in fit else B.ROW_START[cls]
        mod = model(p, n, ab)
        err = 100.0 * (mod - bench) / bench
        worst[role] = max(worst[role], abs(err))
        cnt[role] += 1
        bad += (mism != 0) or abs(err) > tol
        print(f"{name:24} {role:5} {n:3d} {B.plan_of(p, n).period:6d} {B.row_floor(p):5d} {bench:6d} {mod:6.0f} {err:7.2f} {mism:10d}")
    print(f"max |error| calibration PE counts {worst['CAL']:.2f} % ({cnt['CAL']} runs), HELD-OUT PE counts {worst['HOLD']:.2f} % ({cnt['HOLD']} runs); tolerance {tol} %")
    return bad


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("ckpt")
    ap.add_argument("--picks", action="store_true")
    ap.add_argument("--report", nargs="+", metavar="DIR")
    ap.add_argument("--tol", type=float, default=2.0)
    a = ap.parse_args()
    prog, _, _ = P.build_program(a.ckpt, split="test")
    if a.picks:
        cal, hold = picks(prog)
        print("CAL", " ".join(cal))
        print("HOLD", " ".join(hold))
        return 0
    return 1 if report(prog, a.report, a.tol) else 0


if __name__ == "__main__":
    sys.exit(main())
