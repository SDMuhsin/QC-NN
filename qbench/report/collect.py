"""One :class:`RunSummary` per grid job, read from the run directory and the scheduler's state file."""
from __future__ import annotations

import json
import math
import statistics
from dataclasses import dataclass, field
from typing import Any

from ..data import get_dataset_spec
from ..grid.jobs import Job
from ..grid.spec import GridSpec
from ..results.rundir import RunDir

MISSING = "missing"  # no epoch record and no scheduler state: never started


@dataclass
class Epoch:
    """What the anomaly checks need of one epoch record."""

    epoch: int
    stage: int
    val_acc: float
    train_acc: float


@dataclass
class RunSummary:
    """A run's outcome: validation accuracy per epoch, the trainer's best epoch (``summary.json``: the best selectable
    and deployable epoch), timing and the method's statistics of that best epoch."""

    dataset: str
    model: str
    method: str
    kd: bool
    num_classes: int
    epochs: int  # planned
    status: str  # scheduler status (pending / running / done / failed / blocked), or ``MISSING``
    history: list[Epoch] = field(default_factory=list)
    s_per_epoch: float = math.nan  # mean wall-clock seconds of one epoch (train + validation)
    stats: dict[str, float] = field(default_factory=dict)  # method statistics of the best epoch
    finite: bool = True  # every logged number is finite
    best_epoch: int = -1  # the trainer's best epoch (-1: none selected yet)
    best_acc: float = math.nan  # its validation top-1

    @property
    def key(self) -> str:
        """``<dataset>/<model>/<method>[_kd]``."""
        return f"{self.dataset}/{self.model}/{self.method}{'_kd' if self.kd else ''}"

    @property
    def epochs_done(self) -> int:
        """Number of epochs with a record."""
        return len(self.history)

    @property
    def last_acc(self) -> float:
        """Validation top-1 of the last epoch (NaN without epochs)."""
        return self.history[-1].val_acc if self.history else math.nan

    @property
    def last_train_acc(self) -> float:
        """Training top-1 of the last epoch (NaN without epochs)."""
        return self.history[-1].train_acc if self.history else math.nan


def _numbers(obj: Any) -> list[float]:
    """Every number in a nested JSON value."""
    if isinstance(obj, dict):
        return [x for v in obj.values() for x in _numbers(v)]
    if isinstance(obj, (list, tuple)):
        return [x for v in obj for x in _numbers(v)]
    return [float(obj)] if isinstance(obj, (int, float)) and not isinstance(obj, bool) else []


def method_stats(stats: dict[str, float]) -> dict[str, float]:
    """The headline statistics of a method's per-epoch ``stats``: the weight-weighted scalars ``sparsity`` / ``plus_one``
    the methods log, and the scalar entries the anomaly checks read."""
    keys = ("sparsity", "plus_one", "ones", "qc_proof", "ternary_ok", "ternary_max_distinct", "nonbinary_input_frac")
    return {k: stats[k] for k in keys if k in stats}


def _best(run: RunDir) -> tuple[int, float]:
    """``(epoch, val top-1)`` of ``summary.json``'s best; ``(-1, nan)`` without one."""
    if not run.summary.exists():
        return -1, math.nan
    best = json.loads(run.summary.read_text())["best"]
    return (best["epoch"], best["val_acc1"]) if best["epoch"] >= 0 else (-1, math.nan)


def summarize(job: Job, spec: GridSpec, status: str) -> RunSummary:
    """Read ``job``'s run directory."""
    run = RunDir(job.run_dir)
    records = run.records()
    best_epoch, best_acc = _best(run)
    at_best = next((r for r in records if r["epoch"] == best_epoch), None)
    history = [Epoch(r["epoch"], r["stage"], r["val"]["acc1"], r["train"]["acc1"]) for r in records]
    times = [r["epoch_time_s"] for r in records]
    return RunSummary(job.dataset, job.model, job.method, job.kd, get_dataset_spec(job.dataset).num_classes,
                      spec.epochs, status, history, statistics.fmean(times) if times else math.nan,
                      method_stats(at_best["method"]) if at_best else {},
                      all(math.isfinite(x) for r in records for x in _numbers(r)), best_epoch, best_acc)


def collect(spec: GridSpec, jobs: list[Job]) -> list[RunSummary]:
    """A summary per job, with the scheduler's status when its state file exists."""
    state: dict[str, dict[str, Any]] = {}
    if spec.state_path.exists():
        state = json.loads(spec.state_path.read_text())
    return [summarize(job, spec, state.get(job.key, {}).get("status", MISSING)) for job in jobs]
