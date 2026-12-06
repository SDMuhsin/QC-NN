"""Deterministic class-stratified validation holdout from the official training set."""
from __future__ import annotations

import hashlib
from collections.abc import Sequence

import numpy as np


def holdout(targets: Sequence[int], per_class: int, seed: int) -> tuple[np.ndarray, np.ndarray]:
    """Split train indices into (train, val): ``per_class`` random images of every class go to val.

    The draw depends only on ``targets``, ``per_class`` and ``seed``.  Both index arrays are sorted.
    """
    targets = np.asarray(targets)
    rng = np.random.default_rng(seed)
    val = []
    for c in np.unique(targets):
        idx = np.flatnonzero(targets == c)
        if len(idx) <= per_class:
            raise ValueError(f"class {c} has {len(idx)} images, cannot hold out {per_class}")
        val.append(rng.choice(idx, per_class, replace=False))
    val_idx = np.sort(np.concatenate(val))
    mask = np.ones(len(targets), dtype=bool)
    mask[val_idx] = False
    return np.flatnonzero(mask), val_idx


def digest(indices: np.ndarray) -> str:
    """Short SHA-256 of an index array (recorded in run metadata to pin the split)."""
    return hashlib.sha256(np.ascontiguousarray(indices, dtype=np.int64).tobytes()).hexdigest()[:16]
