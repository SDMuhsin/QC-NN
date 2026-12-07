"""The grid spec file: what to run, the grid-only settings, and the scheduling budget.

Example: ``configs/grid/smoke5.yaml``.  Overrides are the dotted ``key.sub=value`` strings of ``qbench train``.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path

from .. import config as config_mod
from ..config import REPO_ROOT


@dataclass
class CostClass:
    """What one running job of this class takes from the scheduler's budgets."""

    slots: int = 1  # share of one GPU's ``gpu_slots`` (memory and compute)
    workers: int = 4  # dataloader worker processes (``data.num_workers``) counted against ``worker_budget``


@dataclass
class Rule:
    """Applies to the jobs matching every non-empty selector: sets the cost class (the first matching rule that names
    one wins) and adds dotted overrides (those of every matching rule, in order, after the grid-wide ``overrides``)."""

    dataset: str = ""
    model: str = ""
    method: str = ""
    cost: str = ""
    set: list[str] = field(default_factory=list)

    def matches(self, dataset: str, model: str, method: str) -> bool:
        """True when every non-empty selector equals the job's value."""
        return all(want in ("", got) for want, got in ((self.dataset, dataset), (self.model, model),
                                                       (self.method, method)))


@dataclass
class GridSpec:
    """A grid: ``datasets x models x (fp + methods x distill)``, one seed."""

    name: str
    datasets: list[str]
    models: list[str]
    methods: list[str]
    distill: list[bool] = field(default_factory=lambda: [False, True])  # KD settings run for every method (not fp)
    epochs: int = 5
    seed: int = 0
    out_root: str = "runs/qbench"  # relative paths are relative to the repository root
    init_from_fp: list[str] = field(default_factory=list)  # methods whose ``model.init`` is the FP run's best.pt
    overrides: list[str] = field(default_factory=list)  # every run
    rules: list[Rule] = field(default_factory=list)  # per (dataset, model, method) cost class and overrides
    gpus: list[int] = field(default_factory=lambda: [0])
    gpu_slots: int = 12  # capacity of each GPU, in slots
    worker_budget: int = 40  # dataloader workers over all running jobs
    cost_classes: dict[str, CostClass] = field(default_factory=lambda: {"light": CostClass()})
    default_cost: str = "light"

    @property
    def root(self) -> Path:
        """Absolute ``out_root``."""
        return Path(self.out_root) if Path(self.out_root).is_absolute() else REPO_ROOT / self.out_root

    @property
    def state_path(self) -> Path:
        """Job states written by the scheduler."""
        return self.root / f"grid_{self.name}_state.json"

    @property
    def pid_path(self) -> Path:
        """Process id of the running grid scheduler."""
        return self.root / f"grid_{self.name}.pid"

    @property
    def log_dir(self) -> Path:
        """One log file per run."""
        return self.root / f"grid_{self.name}_logs"

    def summary_path(self, suffix: str) -> Path:
        """``grid_<name>_summary.<suffix>``."""
        return self.root / f"grid_{self.name}_summary.{suffix}"


def load_spec(path: str | Path) -> GridSpec:
    """Read and validate a grid spec file."""
    spec = config_mod.from_dict(GridSpec, config_mod.load_yaml(path), "grid")
    spec.cost_classes = {k: v if isinstance(v, CostClass) else config_mod.from_dict(CostClass, v, f"cost_classes.{k}")
                         for k, v in spec.cost_classes.items()}
    _validate(spec)
    return spec


def _validate(spec: GridSpec) -> None:
    for rule in spec.rules:
        if rule.cost and rule.cost not in spec.cost_classes:
            raise ValueError(f"rules: unknown cost class {rule.cost!r}")
    if spec.default_cost not in spec.cost_classes:
        raise ValueError(f"default_cost: unknown cost class {spec.default_cost!r}")
    if not spec.distill or len(set(spec.distill)) != len(spec.distill):
        raise ValueError(f"distill: needs distinct values from [false, true], got {spec.distill}")
    for name, cls in spec.cost_classes.items():
        if cls.slots > spec.gpu_slots or cls.workers > spec.worker_budget:
            raise ValueError(f"cost class {name!r} exceeds the GPU / worker budget and could never run")
