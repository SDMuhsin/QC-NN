"""Expansion of a grid spec into jobs: names, directories, train overrides, cost class and the FP dependency."""
from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path

from .spec import GridSpec


@dataclass(frozen=True)
class Job:
    """One training run of the grid."""

    dataset: str
    model: str
    method: str
    kd: bool
    name: str  # run directory name, ``<method>[_kd]_s<seed>`` (what ``Config.run_name`` gives for these overrides)
    run_dir: Path
    log_path: Path
    cost: str  # key of ``GridSpec.cost_classes``
    needs: str  # key of the FP job whose best checkpoint this job reads (teacher or init); "" when it reads none
    overrides: tuple[str, ...]  # arguments of ``qbench train``

    @property
    def key(self) -> str:
        """Unique id ``<dataset>/<model>/<name>``."""
        return f"{self.dataset}/{self.model}/{self.name}"


def _cost(spec: GridSpec, dataset: str, model: str, method: str) -> str:
    return next((r.cost for r in spec.rules if r.cost and r.matches(dataset, model, method)), spec.default_cost)


def _job(spec: GridSpec, dataset: str, model: str, method: str, kd: bool) -> Job:
    name = f"{method}{'_kd' if kd else ''}_s{spec.seed}"
    root = spec.root
    fp_name = f"fp_s{spec.seed}"
    cost = _cost(spec, dataset, model, method)
    overrides = [f"data.name={dataset}", f"model.name={model}", f"method.name={method}",
                 f"train.epochs={spec.epochs}", f"train.seed={spec.seed}", f"run.out_root={root}",
                 f"distill.enabled={'true' if kd else 'false'}"]  # explicit: the QC recipe turns KD on by default
    if method in spec.init_from_fp:
        overrides.append(f"model.init={root / dataset / model / fp_name / 'checkpoints' / 'best.pt'}")
    overrides += [*spec.overrides, *(o for r in spec.rules if r.matches(dataset, model, method) for o in r.set),
                  f"data.num_workers={spec.cost_classes[cost].workers}"]
    return Job(dataset, model, method, kd, name, root / dataset / model / name,
               spec.log_dir / f"{dataset}_{model}_{name}.log", cost,
               f"{dataset}/{model}/{fp_name}" if kd or method in spec.init_from_fp else "", tuple(overrides))


def expand(spec: GridSpec) -> list[Job]:
    """All jobs in scheduling order: every FP run first (they are the teachers), then dataset by dataset the
    methods without and with distillation."""
    cells = [(d, m) for d in spec.datasets for m in spec.models]
    jobs = [_job(spec, d, m, "fp", False) for d, m in cells]
    for d, m in cells:
        jobs += [_job(spec, d, m, method, kd) for method in spec.methods for kd in (False, True)]
    return jobs
