"""The trials of a search spec: full override lists, validated through qbench's own config resolution."""
from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Any

from .. import config as config_mod
from ..config import from_dict
from ..methods import METHODS
from .sampler import sample
from .spec import SearchSpec

NUM_WORKERS = 4


@dataclass
class Trial:
    """One training run: its place in the search, the sampled values and the complete ``qbench train`` overrides."""

    model: str
    method: str
    index: int
    sampled: dict[str, Any]
    overrides: list[str]

    @property
    def trial_id(self) -> str:
        """``<model>/<method>/t<NN>``: also the run directory below ``<out_root>/<dataset>``."""
        return f"{self.model}/{self.method}/t{self.index:02d}"


def fmt(value: Any) -> str:
    """An override value that YAML reads back as the same type (floats keep a dot: ``1.0e-05``, never ``1e-05``)."""
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, float):
        s = f"{value:.4g}"
        mantissa, e, exponent = s.partition("e")
        if "." not in mantissa:
            mantissa += ".0"
        return mantissa + e + exponent
    return str(value)


def build_trial(spec: SearchSpec, method: str, model: str, index: int) -> Trial:
    """Trial ``index``: base + fixed overrides, then (trial 0) the recipe_trial overrides or the sampled values."""
    m = spec.method(method)
    sampled = sample(spec, method, model, index)
    overrides = [f"data.name={spec.dataset}", f"model.name={model}", f"method.name={method}",
                 f"train.epochs={spec.epochs}", f"run.out_root={spec.out_root}",
                 f"run.name={method}/t{index:02d}", f"data.num_workers={NUM_WORKERS}",
                 *spec.fixed, *spec.model_fixed.get(model, []), *m.fixed,
                 *(m.recipe_trial if index == 0 else []), *(f"{k}={fmt(v)}" for k, v in sampled.items())]
    return Trial(model, method, index, sampled, overrides)


def _get(tree: dict[str, Any], key: str) -> Any:
    for part in key.split("."):
        tree = tree[part]
    return tree


def validate(spec: SearchSpec, trial: Trial) -> str:
    """Resolve the trial's config as ``qbench train`` would (no training); raise on unknown keys / bad values, on a
    sampled value that does not come back unchanged, or on a metacharacter that would break the shell line.
    Returns the run directory."""
    for o in trial.overrides:
        if any(c in o for c in " \t\"'$&|;<>()*?`\\#!{}[]~"):
            raise ValueError(f"{trial.trial_id}: override {o!r} is not shell-plain")
    cfg = config_mod.resolve(None, trial.overrides)
    from_dict(METHODS[cfg.method.name].Params, cfg.method.params, f"{trial.trial_id} method.params")
    tree = cfg.to_dict()
    for key, value in trial.sampled.items():
        got = _get(tree, key)
        if got != value or (isinstance(value, float) and not math.isfinite(got)):
            raise ValueError(f"{trial.trial_id}: {key}: sampled {value!r} resolves to {got!r}")
    return str(cfg.run_dir)


def build_all(spec: SearchSpec) -> list[Trial]:
    """Every validated trial, ordered by model, method, index; run directories must be pairwise distinct."""
    trials = [build_trial(spec, method, model, i)
              for model in spec.models for method in spec.methods for i in range(spec.n_trials)]
    dirs = [validate(spec, t) for t in trials]
    if len(set(dirs)) != len(dirs):
        raise ValueError("trials share a run directory")
    return trials
