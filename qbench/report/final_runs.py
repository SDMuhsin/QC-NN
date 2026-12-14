"""One CSV row per final run (``<root>/<dataset>/<model>/<method>/s<seed>``): validation best, official-test evaluation of
the best and the last checkpoint, and the method's final statistics (``python -m qbench final collect``)."""
from __future__ import annotations

import csv
import json
import math
from pathlib import Path
from typing import Any

from ..results.rundir import RunDir

COLUMNS = ["method", "seed", "best_val_acc1", "best_epoch", "test_acc1_best", "test_acc5_best", "test_acc1_last",
           "sparsity", "coef_zero", "stage_at_best", "elapsed"]


def _eval(run: RunDir, ckpt: str) -> dict[str, Any]:
    """``eval_test_<ckpt>.json`` (written by ``qbench eval``; may hold NaN, which ``json`` reads)."""
    return json.loads((run.path / f"eval_test_{ckpt}.json").read_text())


def read_run(path: Path, method: str, seed: int) -> dict[str, Any]:
    """The CSV row of one finished run; ``elapsed`` is the sum of its epochs' wall-clock seconds, the method statistics
    are those of the last epoch (empty when the method does not log them)."""
    run = RunDir(path)
    records = run.records()
    best = json.loads(run.summary.read_text())["best"]
    test_best, test_last = _eval(run, "best"), _eval(run, "last")
    final = records[-1]["method"]
    return {"method": method, "seed": seed, "best_val_acc1": best["val_acc1"], "best_epoch": best["epoch"],
            "test_acc1_best": test_best["acc1"], "test_acc5_best": test_best["acc5"], "test_acc1_last": test_last["acc1"],
            "sparsity": final.get("sparsity", ""), "coef_zero": final.get("coef_zero", ""),
            "stage_at_best": test_best["stage"], "elapsed": round(sum(r["epoch_time_s"] for r in records), 1)}


def collect(root: Path, dataset: str, model: str, methods: list[str], seeds: list[int], out: Path) -> list[dict[str, Any]]:
    """Write one row per ``method`` x ``seed`` to ``out`` (CSV) and return the rows."""
    rows = [read_run(root / dataset / model / m / f"s{s}", m, s) for m in methods for s in seeds]
    with open(out, "w", newline="") as fh:
        w = csv.DictWriter(fh, COLUMNS)
        w.writeheader()
        w.writerows(rows)
    return rows


def read_csv(path: Path) -> list[dict[str, Any]]:
    """The rows of a :func:`collect` CSV with numbers parsed (empty cells: NaN)."""
    def num(v: str) -> float:
        return float(v) if v != "" else math.nan
    with open(path, newline="") as fh:
        return [{"method": r["method"], "seed": int(r["seed"]), **{k: num(r[k]) for k in COLUMNS[2:]}} for r in csv.DictReader(fh)]
