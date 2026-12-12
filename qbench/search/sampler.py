"""Deterministic trial sampling: every value has its own generator seeded from a stable hash of
(spec seed, method, model, trial, key), so adding a method, model or key never changes any other sample."""
from __future__ import annotations

import hashlib
import math
from typing import Any

import numpy as np

from .spec import Dist, SearchSpec


def _rng(seed: int, method: str, model: str, trial: int, key: str) -> np.random.Generator:
    digest = hashlib.sha256(f"{seed}|{method}|{model}|{trial}|{key}".encode()).digest()
    return np.random.default_rng(int.from_bytes(digest[:8], "big"))


def draw(dist: Dist, rng: np.random.Generator) -> Any:
    """One value of ``dist``; floats rounded to 4 significant digits (and kept inside [low, high])."""
    if dist.dist == "choice":
        return dist.values[int(rng.integers(len(dist.values)))]
    if dist.dist == "loguniform":
        x = math.exp(rng.uniform(math.log(dist.low), math.log(dist.high)))
    else:
        x = float(rng.uniform(dist.low, dist.high))
    return min(max(float(f"{x:.4g}"), dist.low), dist.high)


def sample(spec: SearchSpec, method: str, model: str, trial: int) -> dict[str, Any]:
    """The searched values of one trial, {override key: value}; trial 0 is the recipe: nothing sampled."""
    if trial == 0:
        return {}
    dists = spec.method(method).dists(model)
    return {key: draw(dist, _rng(spec.seed, method, model, trial, key)) for key, dist in dists.items()}
