"""Read-only collection of a search's results from its run directories into one CSV."""
from __future__ import annotations

import csv
import json
import math
from pathlib import Path
from typing import Any

from ..results.rundir import RunDir
from .spec import SearchSpec
from .trials import Trial, build_all

STATS = ("sparsity", "coef_zero", "plus_one")  # ternary / qc / binary headline statistic, taken at the best epoch
COLUMNS = ["trial_id", "method", "model", "status", "epochs_done", "best_epoch", "best_val_acc1", "last_val_acc1", *STATS]


def trial_row(spec: SearchSpec, trial: Trial) -> dict[str, Any]:
    """One trial's outcome; ``status`` is missing (no record), running (fewer records than epochs) or done."""
    run = RunDir(Path(spec.out_root) / spec.dataset / trial.model / trial.method / f"t{trial.index:02d}")
    records = run.records()
    best = json.loads(run.summary.read_text())["best"] if run.summary.exists() else {"epoch": -1, "val_acc1": math.nan}
    at_best = next((r for r in records if r["epoch"] == best["epoch"]), None)
    status = "missing" if not records else "done" if len(records) >= spec.epochs else "running"
    row: dict[str, Any] = {"trial_id": trial.trial_id, "method": trial.method, "model": trial.model, "status": status,
                           "epochs_done": len(records), "best_epoch": best["epoch"], "best_val_acc1": best["val_acc1"],
                           "last_val_acc1": records[-1]["val"]["acc1"] if records else math.nan}
    for k in STATS:
        row[k] = at_best["method"].get(k, "") if at_best else ""
    return row


def collect(spec: SearchSpec, path: str | Path) -> list[dict[str, Any]]:
    """Write one row per trial to ``path`` (CSV) and return the rows."""
    rows = [trial_row(spec, t) for t in build_all(spec)]
    with open(path, "w", newline="") as fh:
        w = csv.DictWriter(fh, COLUMNS)
        w.writeheader()
        w.writerows(rows)
    return rows
