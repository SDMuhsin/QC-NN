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


def subsample(targets: Sequence[int], indices: np.ndarray, per_class: int, seed: int) -> np.ndarray:
    """The sorted subset of ``indices`` with at most ``per_class`` random images of every class (0 keeps all).

    The draw depends only on ``targets``, ``indices``, ``per_class`` and ``seed``; classes with fewer images keep all.
    """
    if per_class <= 0:
        return indices
    labels = np.asarray(targets)[indices]
    rng = np.random.default_rng(seed)
    kept = []
    for c in np.unique(labels):
        pool = indices[labels == c]
        kept.append(pool if len(pool) <= per_class else rng.choice(pool, per_class, replace=False))
    return np.sort(np.concatenate(kept))
