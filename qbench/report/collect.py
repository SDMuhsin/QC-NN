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
    """A run's outcome: validation accuracy per epoch, timing and the method's statistics of the last epoch."""

    dataset: str
    model: str
    method: str
    kd: bool
    num_classes: int
    epochs: int  # planned
    status: str  # scheduler status (pending / running / done / failed / blocked), or ``MISSING``
    history: list[Epoch] = field(default_factory=list)
    s_per_epoch: float = math.nan  # mean wall-clock seconds of one epoch (train + validation)
    stats: dict[str, float] = field(default_factory=dict)  # method statistics of the last epoch
    finite: bool = True  # every logged number is finite

    @property
    def key(self) -> str:
        """``<dataset>/<model>/<method>[_kd]``."""
        return f"{self.dataset}/{self.model}/{self.method}{'_kd' if self.kd else ''}"

    @property
    def epochs_done(self) -> int:
        """Number of epochs with a record."""
        return len(self.history)

    @property
    def best_acc(self) -> float:
        """Best validation top-1 over the epochs (NaN without epochs)."""
        return max((e.val_acc for e in self.history), default=math.nan)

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
    """The headline statistics of a method's per-epoch ``stats``: mean over the per-layer ``<prefix>/<layer>`` entries
    for ``sparsity`` and ``plus_one``, and the scalar entries the anomaly checks read."""
    out: dict[str, float] = {}
    for prefix in ("sparsity", "plus_one"):
        values = [v for k, v in stats.items() if k.startswith(prefix + "/")]
        if values:
            out[prefix] = statistics.fmean(values)
    for key in ("ones", "qc_proof", "ternary_ok", "ternary_max_distinct", "nonbinary_input_frac"):
        if key in stats:
            out[key] = stats[key]
    return out


def summarize(job: Job, spec: GridSpec, status: str) -> RunSummary:
    """Read ``job``'s run directory."""
    records = RunDir(job.run_dir).records()
    history = [Epoch(r["epoch"], r["stage"], r["val"]["acc1"], r["train"]["acc1"]) for r in records]
    times = [r["epoch_time_s"] for r in records]
    return RunSummary(job.dataset, job.model, job.method, job.kd, get_dataset_spec(job.dataset).num_classes,
                      spec.epochs, status, history, statistics.fmean(times) if times else math.nan,
                      method_stats(records[-1]["method"]) if records else {},
                      all(math.isfinite(x) for r in records for x in _numbers(r)))


def collect(spec: GridSpec, jobs: list[Job]) -> list[RunSummary]:
    """A summary per job, with the scheduler's status when its state file exists."""
    state: dict[str, dict[str, Any]] = {}
    if spec.state_path.exists():
        state = json.loads(spec.state_path.read_text())
    return [summarize(job, spec, state.get(job.key, {}).get("status", MISSING)) for job in jobs]
