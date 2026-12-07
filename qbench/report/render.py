"""The summary table (Markdown + CSV) and the anomaly section."""
from __future__ import annotations

import csv
import math
from pathlib import Path

from ..grid.spec import GridSpec
from .anomalies import Anomaly
from .collect import RunSummary

COLUMNS = ["dataset", "model", "method", "kd", "status", "epochs_done", "best_val_acc", "last_val_acc", "s_per_epoch",
           "sparsity", "plus_one", "ones", "qc_proof"]


def _row(r: RunSummary) -> dict[str, object]:
    return {"dataset": r.dataset, "model": r.model, "method": r.method, "kd": "kd" if r.kd else "-",
            "status": r.status, "epochs_done": f"{r.epochs_done}/{r.epochs}", "best_val_acc": r.best_acc,
            "last_val_acc": r.last_acc, "s_per_epoch": r.s_per_epoch,
            **{k: r.stats.get(k, math.nan) for k in ("sparsity", "plus_one", "ones", "qc_proof")}}


def _fmt(value: object, column: str) -> str:
    if isinstance(value, float):
        if math.isnan(value):
            return ""
        return f"{value:.0f}" if column == "s_per_epoch" else f"{value:.2f}"
    return str(value)


def markdown(spec: GridSpec, runs: list[RunSummary], anomalies: list[Anomaly]) -> str:
    """The report text."""
    lines = [f"# Grid {spec.name}: {len(runs)} runs, {spec.epochs} epochs", "",
             "Accuracies are top-1 on the held-out validation split (%); `best_val_acc` is the trainer's best "
             "selectable, deployable epoch (`summary.json`).  `sparsity`, `plus_one`, `ones`, `qc_proof` are taken at that "
             "best epoch: `sparsity`: fraction of zero quantized weights over all layers (weight-weighted); `plus_one`: "
             "fraction of +1 quantized weights (weight-weighted); `ones`: mean over the binary QC-conv inputs of the "
             "fraction of ones, measured in eval mode on the validation images; `qc_proof`: 1 = every QC layer "
             "passed the structure proof.", "", f"## ANOMALIES ({len(anomalies)})", ""]
    lines += [f"- `{a.run}` **{a.rule}**: {a.detail}" for a in anomalies] or ["none"]
    lines += ["", "## Results", "", "| " + " | ".join(COLUMNS) + " |", "|" + "---|" * len(COLUMNS)]
    lines += ["| " + " | ".join(_fmt(row[c], c) for c in COLUMNS) + " |" for row in map(_row, runs)]
    return "\n".join(lines) + "\n"


def write_report(spec: GridSpec, runs: list[RunSummary], anomalies: list[Anomaly]) -> tuple[Path, Path]:
    """Write ``grid_<name>_summary.md`` and ``.csv`` into the grid's output root."""
    md, csv_path = spec.summary_path("md"), spec.summary_path("csv")
    md.write_text(markdown(spec, runs, anomalies))
    with open(csv_path, "w", newline="") as fh:
        writer = csv.DictWriter(fh, COLUMNS)
        writer.writeheader()
        writer.writerows(_row(r) for r in runs)
    return md, csv_path
