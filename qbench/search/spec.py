"""The search spec file (``configs/search/*.yaml``): the space, the trial budget and the cluster job layout.

Every method of ``methods`` is searched on every model of ``models``.  Overrides are the dotted ``key.sub=value``
strings of ``qbench train``.  Example: ``configs/search/example.yaml``.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from ..config import from_dict, load_yaml

DISTS = ("loguniform", "uniform", "choice")


@dataclass
class Dist:
    """One searched override value: ``loguniform`` / ``uniform`` on [low, high], or ``choice`` of ``values``."""

    dist: str
    low: float = 0.0
    high: float = 0.0
    values: list[Any] = field(default_factory=list)

    def __post_init__(self) -> None:
        if self.dist not in DISTS:
            raise ValueError(f"dist {self.dist!r}: expected one of {DISTS}")
        if self.dist == "choice":
            if not self.values:
                raise ValueError("choice needs non-empty values")
        elif not self.low < self.high or (self.dist == "loguniform" and self.low <= 0):
            raise ValueError(f"{self.dist}: need low < high (and low > 0 for loguniform), got {self.low}, {self.high}")


@dataclass
class MethodSpec:
    """One method's search: ``space`` {override key: dist}, ``model_space`` {model: {key: dist}} replacing keys of
    ``space`` for that model, ``fixed`` overrides, ``recipe_trial`` (extra overrides of trial 0, which has no sampled
    value), and the job layout."""

    space: dict[str, Any] = field(default_factory=dict)
    model_space: dict[str, Any] = field(default_factory=dict)
    fixed: list[str] = field(default_factory=list)
    recipe_trial: list[str] = field(default_factory=list)
    trials_per_job: int = 3  # trials running concurrently on the job's one GPU
    time: str = "00:30:00"  # sbatch --time (quote it in YAML)

    def dists(self, model: str) -> dict[str, Dist]:
        """The searched keys for ``model``."""
        merged = {**self.space, **(self.model_space.get(model) or {})}
        return {k: from_dict(Dist, v, f"space.{k}") for k, v in merged.items()}


@dataclass
class SearchSpec:
    """A whole search: ``n_trials`` per (model, method) on one dataset, written as sbatch scripts."""

    name: str
    seed: int  # sampler seed
    n_trials: int  # per (model, method), trial 0 = the recipe
    epochs: int
    dataset: str
    models: list[str]
    out_root: str  # run directories: <out_root>/<dataset>/<model>/<method>/t<NN>
    snapshot: str  # absolute path of the code snapshot the scripts run
    methods: dict[str, Any]
    fixed: list[str] = field(default_factory=list)  # overrides of every trial
    model_fixed: dict[str, list[str]] = field(default_factory=dict)  # overrides per model (init / teacher paths)

    def method(self, name: str) -> MethodSpec:
        """The parsed :class:`MethodSpec` of ``name``."""
        return from_dict(MethodSpec, self.methods[name], f"methods.{name}")


def load_spec(path: str | Path) -> SearchSpec:
    """Read and validate a search spec (unknown keys, bad distributions, unquoted times raise)."""
    spec = from_dict(SearchSpec, load_yaml(path), str(path))
    if spec.n_trials < 1 or not spec.models or not spec.methods or not Path(spec.snapshot).is_absolute():
        raise ValueError(f"{path}: need n_trials >= 1, models, methods and an absolute snapshot path")
    for model in spec.model_fixed:
        if model not in spec.models:
            raise KeyError(f"{path}: model_fixed names {model!r}, not in models {spec.models}")
    for name in spec.methods:
        method = spec.method(name)
        if method.trials_per_job < 1:
            raise ValueError(f"{path}: methods.{name}.trials_per_job must be >= 1")
        for model in spec.models:
            method.dists(model)
        for model in method.model_space:
            if model not in spec.models:
                raise KeyError(f"{path}: methods.{name}.model_space names {model!r}, not in models {spec.models}")
    return spec
