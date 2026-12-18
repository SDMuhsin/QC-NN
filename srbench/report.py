"""The benchmark's main table: Y-PSNR and Y-SSIM per arm and test set, mean +- sd over seeds, with the bicubic floor.

``python -m srbench.report ROOT [ROOT ...] --out DIR``

A ROOT is a directory of run directories (``ROOT/<arm>/summary.json``, as ``srbench.runqueue`` writes them, one root per
seed) or a run directory itself.  The arm and the seed of a run are read from its ``summary.json`` (``method``, ``seed``),
never from the path, so seeds can live in any layout.  Every number comes from the ``results`` of the summary files and
the bicubic row from ``srbench.evaluate`` (MATLAB-compatible bicubic, the same test sets); nothing is typed in.

A run directory whose ``summary.json`` is missing or lacks a finite PSNR and SSIM for every test set is an error
(``--allow-unfinished`` only lets directories without a ``summary.json`` pass as pending, listed in the notes, never
with partial numbers; the efficiency table then shows arms without a trained ``final.pt`` as pending rows).  Arms with different seed counts are flagged.  The sd is the sample sd (n - 1).

Writes ``<metric>.{md,csv,tex}`` per metric (``psnr_y``, ``ssim_y``), ``runs.csv`` (every run's numbers and path),
``efficiency.{md,csv,tex}`` (``srbench.efficiency``; ``--no-efficiency`` skips it) and ``report.md`` (all of it).
"""
from __future__ import annotations

import argparse
import csv
import json
import math
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path

import numpy as np

from .data import TEST_SETS
from .methods import ARMS

METRICS = {"psnr_y": ("Y-PSNR (dB)", 2), "ssim_y": ("Y-SSIM", 4)}
BICUBIC = "bicubic"


class IncompleteRun(ValueError):
    """A run directory without final results."""


@dataclass(frozen=True)
class Run:
    arm: str
    seed: int
    dir: Path
    results: dict[str, dict[str, float]]
    iters: int


def load_run(run_dir: Path) -> Run:
    """The finished run in ``run_dir``; ``IncompleteRun`` if its summary lacks a finite value for any set and metric."""
    path = run_dir / "summary.json"
    if not path.exists():
        raise IncompleteRun(f"{run_dir}: no summary.json (run not finished)")
    s = json.loads(path.read_text())
    res = s.get("results")
    if not isinstance(res, dict):
        raise IncompleteRun(f"{path}: no 'results'")
    for name in TEST_SETS:
        for metric in METRICS:
            v = res.get(name, {}).get(metric)
            if not isinstance(v, (int, float)) or not math.isfinite(v):
                raise IncompleteRun(f"{path}: results[{name!r}][{metric!r}] is missing or not finite ({v!r})")
    if s.get("method") not in ARMS or not isinstance(s.get("seed"), int):
        raise IncompleteRun(f"{path}: 'method' / 'seed' missing or unknown ({s.get('method')!r}, {s.get('seed')!r})")
    return Run(s["method"], s["seed"], run_dir, {n: {m: float(res[n][m]) for m in METRICS} for n in TEST_SETS},
               int(s.get("iters", 0)))


def find_runs(roots: list[Path], allow_unfinished: bool = False, pending: list[Path] | None = None) -> list[Run]:
    """All runs under ``roots`` (a root is a run directory or a directory of them).  Duplicate (arm, seed): error."""
    dirs: list[Path] = []
    for root in roots:
        if (root / "summary.json").exists():
            dirs.append(root)
            continue
        children = sorted(c for c in root.iterdir() if c.is_dir()) if root.is_dir() else []
        if not children and not allow_unfinished:
            raise IncompleteRun(f"{root}: no summary.json and no run directories")
        dirs += children
    runs: dict[tuple[str, int], Run] = {}
    for d in dirs:
        if allow_unfinished and not (d / "summary.json").exists():
            if pending is not None:
                pending.append(d)
            continue
        run = load_run(d)
        key = (run.arm, run.seed)
        if key in runs:
            raise ValueError(f"arm {run.arm} seed {run.seed} found twice: {runs[key].dir} and {d}")
        runs[key] = run
    return sorted(runs.values(), key=lambda r: (ARMS.index(r.arm), r.seed))


def bicubic_results() -> dict[str, dict[str, float]]:
    """Bicubic (MATLAB imresize, x4) Y-PSNR / Y-SSIM per test set, computed with ``srbench.evaluate``."""
    from .evaluate import bicubic_upscale, evaluate_images, load_sets
    res = evaluate_images(bicubic_upscale, load_sets())
    return {n: {"psnr_y": p, "ssim_y": s} for n, (p, s) in res.items()}


def mean_sd(values) -> tuple[float, float]:
    """(mean, sample sd with ddof=1) of ``values``; nan when empty (sd: fewer than two values)."""
    v = np.asarray(values, dtype=float)
    return (float(v.mean()) if v.size else math.nan, float(v.std(ddof=1)) if v.size > 1 else math.nan)


@dataclass
class Row:
    name: str
    n: int | None                           # seeds; None: deterministic (bicubic)
    mean: dict[str, float]
    sd: dict[str, float]                    # nan when n < 2 or deterministic


def aggregate(runs: list[Run], metric: str, bicubic: dict | None = None, arms: tuple[str, ...] = ARMS) -> list[Row]:
    """One row per arm (n = 0 and nan if the arm has no run), preceded by the bicubic row if given."""
    rows = []
    if bicubic is not None:
        rows.append(Row(BICUBIC, None, {s: bicubic[s][metric] for s in TEST_SETS}, {s: math.nan for s in TEST_SETS}))
    for arm in arms:
        vals = {s: [r.results[s][metric] for r in runs if r.arm == arm] for s in TEST_SETS}
        stats = {s: mean_sd(v) for s, v in vals.items()}
        rows.append(Row(arm, len(vals[TEST_SETS[0]]), {s: m for s, (m, _) in stats.items()},
                        {s: sd for s, (_, sd) in stats.items()}))
    return rows


def seed_count_flags(rows: list[Row]) -> list[str]:
    """Notes on arms whose n differs from the largest n (or has no run)."""
    ns = {r.name: r.n for r in rows if r.n is not None}
    top = max(ns.values(), default=0)
    return [f"{a}: n={n} differs from n={top} of the other arms" if n else f"{a}: no finished run"
            for a, n in ns.items() if n != top]


def cell(mean: float, sd: float, decimals: int, n: int | None, tex: bool = False) -> str:
    if math.isnan(mean):
        return "--" if tex else "-"
    pm = r" $\pm$ " if tex else " ± "
    return f"{mean:.{decimals}f}" + (f"{pm}{sd:.{decimals}f}" if not math.isnan(sd) else "")


def to_markdown(rows: list[Row], metric: str) -> str:
    title, d = METRICS[metric]
    out = f"| arm | n | " + " | ".join(TEST_SETS) + " |\n|---|---|" + "---|" * len(TEST_SETS) + "\n"
    for r in rows:
        out += f"| {r.name} | {'-' if r.n is None else r.n} | " + " | ".join(
            cell(r.mean[s], r.sd[s], d, r.n) for s in TEST_SETS) + " |\n"
    return f"**{title}**, mean ± sd over seeds\n\n" + out


def to_csv_rows(rows: list[Row], metric: str) -> list[list]:
    out = [["arm", "n"] + [f"{s}_{k}" for s in TEST_SETS for k in ("mean", "sd")]]
    for r in rows:
        out.append([r.name, "" if r.n is None else r.n] + [v for s in TEST_SETS for v in (r.mean[s], r.sd[s])])
    return out


def to_latex(rows: list[Row], metric: str) -> str:
    title, d = METRICS[metric]
    body = "".join(f"{r.name.replace('_', chr(92) + '_')} & {'--' if r.n is None else r.n} & " + " & ".join(
        cell(r.mean[s], r.sd[s], d, r.n, tex=True) for s in TEST_SETS) + " \\\\\n" for r in rows)
    return ("\\begin{tabular}{lr" + "c" * len(TEST_SETS) + "}\n\\toprule\n"
            + f"arm & n & " + " & ".join(TEST_SETS) + " \\\\\n\\midrule\n" + body + "\\bottomrule\n\\end{tabular}\n")


def write_csv(path: Path, table: list[list]) -> None:
    with open(path, "w", newline="") as f:
        csv.writer(f).writerows(table)


def write_report(runs: list[Run], out: Path, bicubic: dict | None, notes: list[str],
                 efficiency: Callable[[], tuple[str, list[dict]]] | None = None) -> str:
    """Write every output file under ``out``; returns the text of ``report.md``."""
    out.mkdir(parents=True, exist_ok=True)
    parts, flagged = [], []
    for metric in METRICS:
        rows = aggregate(runs, metric, bicubic)
        flagged = seed_count_flags(rows)
        (out / f"{metric}.md").write_text(to_markdown(rows, metric))
        (out / f"{metric}.tex").write_text(to_latex(rows, metric))
        write_csv(out / f"{metric}.csv", to_csv_rows(rows, metric))
        parts.append(to_markdown(rows, metric))
    write_csv(out / "runs.csv", [["arm", "seed", "iters", "dir"] + [f"{s}_{m}" for s in TEST_SETS for m in METRICS]] + [
        [r.arm, r.seed, r.iters, str(r.dir)] + [r.results[s][m] for s in TEST_SETS for m in METRICS] for r in runs])
    iters = {a: sorted({r.iters for r in runs if r.arm == a}) for a in ARMS}
    notes = notes + [f"{a}: seeds differ in iterations {v}" for a, v in iters.items() if len(v) > 1]
    text = "\n".join(parts)
    if efficiency is not None:
        md, _ = efficiency()
        text += "\n**Efficiency** (body convs, one 320x180 LR input)\n\n" + md
    all_notes = [f"WARNING {x}" for x in flagged + notes]
    text += ("\nNotes\n\n" + "\n".join(f"- {x}" for x in all_notes) + "\n") if all_notes else ""
    (out / "report.md").write_text(text)
    return text


def consistency_notes(runs: list[Run], tol: float = 6e-5) -> list[str]:
    """Runs whose ``results.csv`` differs from their ``summary.json`` by more than the csv rounding."""
    notes = []
    for r in runs:
        path = r.dir / "results.csv"
        if not path.exists():
            notes.append(f"{r.arm} seed {r.seed}: no results.csv")
            continue
        with open(path) as f:
            bad = [row["set"] for row in csv.DictReader(f) if row["set"] in r.results and any(
                abs(float(row[m]) - r.results[row["set"]][m]) > tol for m in METRICS)]
        if bad:
            notes.append(f"{r.arm} seed {r.seed}: results.csv differs from summary.json on {bad}")
    return notes


def main() -> int:
    p = argparse.ArgumentParser(prog="srbench.report")
    p.add_argument("roots", type=Path, nargs="+")
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--allow-unfinished", action="store_true")
    p.add_argument("--no-efficiency", action="store_true")
    p.add_argument("--no-bicubic", action="store_true")
    a = p.parse_args()
    pending: list[Path] = []
    runs = find_runs(a.roots, a.allow_unfinished, pending)
    notes = [f"pending (no summary.json): {d}" for d in pending] + consistency_notes(runs)
    eff = None
    if not a.no_efficiency:
        from . import efficiency as eff_mod

        def eff() -> tuple[str, list[dict]]:
            rows = eff_mod.efficiency_table(a.roots, allow_unfinished=a.allow_unfinished)
            a.out.mkdir(parents=True, exist_ok=True)
            eff_mod.write_csv(a.out / "efficiency.csv", rows)
            (a.out / "efficiency.md").write_text(eff_mod.to_markdown(rows))
            (a.out / "efficiency.tex").write_text(eff_mod.to_latex(rows))
            return eff_mod.to_markdown(rows), rows
    print(write_report(runs, a.out, None if a.no_bicubic else bicubic_results(), notes, eff))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
