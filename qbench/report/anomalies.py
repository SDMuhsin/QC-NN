"""Automatic checks of a grid's results.  Every rule returns :class:`Anomaly` records; thresholds are the defaults of
:class:`Thresholds`."""
from __future__ import annotations

import math
import statistics
from collections import defaultdict
from dataclasses import dataclass

from .collect import MISSING, RunSummary


@dataclass(frozen=True)
class Thresholds:
    """Limits of the checks (accuracies in percentage points)."""

    chance_margin: float = 2.0  # best val acc <= chance + margin
    above_fp: float = 1.0  # a quantized run beats its FP run by more than this
    kd_gap: float = 15.0  # |KD - no KD| best val acc
    epoch_drop: float = 20.0  # val acc fall between consecutive epochs of one stage
    train_val_gap: float = 30.0  # last train acc - last val acc
    max_distinct: int = 3  # ternary kernels
    time_ratio: float = 3.0  # s/epoch over the median of the same dataset + model


@dataclass(frozen=True)
class Anomaly:
    """One finding: the run it concerns (``dataset/model/method[_kd]``), the rule, and the numbers."""

    run: str
    rule: str
    detail: str


def _state_anomalies(r: RunSummary) -> list[Anomaly]:
    if r.status == MISSING:
        return [Anomaly(r.key, "missing", "no run directory records and no scheduler state")]
    out = []
    if r.status in ("failed", "blocked"):
        out.append(Anomaly(r.key, r.status, f"{r.epochs_done}/{r.epochs} epochs done"))
    elif r.epochs_done < r.epochs and r.status not in ("running", "pending"):
        out.append(Anomaly(r.key, "incomplete", f"{r.epochs_done}/{r.epochs} epochs done, status {r.status}"))
    if not r.finite:
        out.append(Anomaly(r.key, "non-finite", "NaN / inf in the logged metrics"))
    return out


def _accuracy_anomalies(r: RunSummary, fp: RunSummary | None, t: Thresholds) -> list[Anomaly]:
    out = []
    chance = 100.0 / r.num_classes
    if r.status == "done" and math.isnan(r.best_acc):
        out.append(Anomaly(r.key, "no-best", "no epoch was selectable and deployable as the best"))
    if r.best_acc <= chance + t.chance_margin:
        out.append(Anomaly(r.key, "chance", f"best val acc {r.best_acc:.2f} <= chance {chance:.2f} + {t.chance_margin}"))
    if fp is not None and r.method != "fp" and r.best_acc > fp.best_acc + t.above_fp:
        out.append(Anomaly(r.key, "above-fp", f"best val acc {r.best_acc:.2f} vs FP {fp.best_acc:.2f}"))
    for prev, cur in zip(r.history, r.history[1:]):
        if cur.stage == prev.stage and prev.val_acc - cur.val_acc > t.epoch_drop:
            out.append(Anomaly(r.key, "epoch-drop", f"val acc {prev.val_acc:.2f} -> {cur.val_acc:.2f} "
                                                    f"(epoch {prev.epoch} -> {cur.epoch})"))
    if r.last_train_acc - r.last_acc > t.train_val_gap:
        out.append(Anomaly(r.key, "train-val-gap", f"train acc {r.last_train_acc:.2f}, val acc {r.last_acc:.2f}"))
    return out


def _stat_anomalies(r: RunSummary, t: Thresholds) -> list[Anomaly]:
    out = []
    distinct = r.stats.get("ternary_max_distinct")
    if distinct is not None and distinct > t.max_distinct:
        out.append(Anomaly(r.key, "ternary", f"a ternary layer has {distinct:.0f} distinct values"))
    if r.stats.get("nonbinary_input_frac", 0.0) > 0:
        out.append(Anomaly(r.key, "binary-input", f"{r.stats['nonbinary_input_frac']:.3g} of a binary input is not in {{0, 1}}"))
    if r.stats.get("qc_proof", 1.0) < 1:
        out.append(Anomaly(r.key, "qc-proof", "the QC structure proof failed"))
    return out


def _pair_anomalies(runs: list[RunSummary], t: Thresholds) -> list[Anomaly]:
    out = []
    by_key = {r.key: r for r in runs}
    for r in runs:
        twin = by_key.get(f"{r.dataset}/{r.model}/{r.method}_kd")
        if not r.kd and twin is not None and abs(twin.best_acc - r.best_acc) > t.kd_gap:
            out.append(Anomaly(twin.key, "kd-gap", f"KD {twin.best_acc:.2f} vs no KD {r.best_acc:.2f}"))
    cells: dict[tuple[str, str], list[RunSummary]] = defaultdict(list)
    for r in runs:
        if not math.isnan(r.s_per_epoch):
            cells[(r.dataset, r.model)].append(r)
    for cell in cells.values():
        median = statistics.median(r.s_per_epoch for r in cell)
        out += [Anomaly(r.key, "slow", f"{r.s_per_epoch:.0f} s/epoch vs median {median:.0f} s")
                for r in cell if r.s_per_epoch > t.time_ratio * median]
    return out


def check(runs: list[RunSummary], thresholds: Thresholds = Thresholds()) -> list[Anomaly]:
    """All anomalies of ``runs`` (a grid's summaries), in run order."""
    t = thresholds
    fps = {(r.dataset, r.model): r for r in runs if r.method == "fp"}
    out: list[Anomaly] = []
    for r in runs:
        out += _state_anomalies(r)
        if r.history:
            out += _accuracy_anomalies(r, fps.get((r.dataset, r.model)), t) + _stat_anomalies(r, t)
    return out + _pair_anomalies([r for r in runs if r.history], t)
