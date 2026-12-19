"""One CSV row per final run (``<root>/<dataset>/<model>/<method>/s<seed>``): validation best, official-test evaluation of
the best and the last checkpoint, the last checkpoint's accuracy to report (``test_acc1_final``, re-evaluated for ttq),
and the method's final statistics (``python -m qbench final collect``)."""
from __future__ import annotations

import csv
import json
import math
from pathlib import Path
from typing import Any

from ..engine.reeval import FILE as REEVAL, file_sha256
from ..results.rundir import RunDir

COLUMNS = ["method", "seed", "best_val_acc1", "best_epoch", "test_acc1_best", "test_acc5_best", "test_acc1_last",
           "test_acc1_reeval", "test_acc1_final", "sparsity", "coef_zero", "stage_at_best", "elapsed"]


def _eval(run: RunDir, ckpt: str) -> dict[str, Any]:
    """``eval_test_<ckpt>.json`` (written by ``qbench eval``; may hold NaN, which ``json`` reads)."""
    return json.loads((run.path / f"eval_test_{ckpt}.json").read_text())


def _reeval_acc1(run: RunDir, records: list[dict[str, Any]]) -> float:
    """Test top-1 in ``reeval.json``, which must exist, come from clean ``qbench/`` code and describe the run's current
    ``last.pt`` (its SHA-256), last epoch (``summary.json``) and stage (the last epoch record); else an error."""
    path = run.path / REEVAL
    if not path.exists():
        raise FileNotFoundError(f"{path}: a ttq run needs its re-evaluation (python -m qbench reeval); its recorded test "
                                "accuracy was evaluated with the wrong kernel gain")
    data = json.loads(path.read_text())
    last_epoch = json.loads(run.summary.read_text())["last"]["epoch"]
    if data.get("qbench_dirty") is not False:
        raise ValueError(f"{path}: written from a qbench/ tree with uncommitted changes (qbench_dirty={data.get('qbench_dirty')})")
    if data["epoch"] != last_epoch or data["stage"] != records[-1]["stage"]:
        raise ValueError(f"{path}: stale, it is for epoch {data['epoch']} stage {data['stage']} but the run ended at epoch "
                         f"{last_epoch} stage {records[-1]['stage']}")
    if data.get("sha256") != file_sha256(run.checkpoints / "last.pt"):
        raise ValueError(f"{path}: stale, it scored a different checkpoints/last.pt than the run's current one")
    return data["test"]["acc1"]


def _final_acc1(run: RunDir, method: str, records: list[dict[str, Any]], test_last: dict[str, Any]) -> tuple[float, float]:
    """``(reeval, final)`` test top-1 of the last checkpoint.  A ttq run's in-run evaluations used a kernel gain the network
    never trained with, so both are its validated ``reeval.json`` value (:func:`_reeval_acc1`; none is an error).  Every
    other method reports its own ``eval_test_last.json`` and ignores ``reeval.json``, which is not read (``reeval`` NaN)."""
    if method != "ttq":
        return math.nan, test_last["acc1"]
    reeval = _reeval_acc1(run, records)
    return reeval, reeval


def read_run(path: Path, method: str, seed: int) -> dict[str, Any]:
    """The CSV row of one finished run; ``elapsed`` is the sum of its epochs' wall-clock seconds, the method statistics
    are those of the last epoch (empty when the method does not log them)."""
    run = RunDir(path)
    records = run.records()
    best = json.loads(run.summary.read_text())["best"]
    test_best, test_last = _eval(run, "best"), _eval(run, "last")
    final = records[-1]["method"]
    reeval, final_acc1 = _final_acc1(run, method, records, test_last)
    return {"method": method, "seed": seed, "best_val_acc1": best["val_acc1"], "best_epoch": best["epoch"],
            "test_acc1_best": test_best["acc1"], "test_acc5_best": test_best["acc5"], "test_acc1_last": test_last["acc1"],
            "test_acc1_reeval": reeval, "test_acc1_final": final_acc1,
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
