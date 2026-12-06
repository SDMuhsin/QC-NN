"""Shared fixtures: a tiny registered synthetic dataset (records which splits were loaded) and a CUDA device."""
from __future__ import annotations

from pathlib import Path

import numpy as np
import pytest
import torch
from torch.utils.data import Dataset

from qbench import config as config_mod
from qbench.config import Config
from qbench.data import DATASETS, DatasetSpec, register

SYNTH = "synthetic"
LOADED_SPLITS: list[bool] = []  # the ``train`` flag of every ``load`` call


class UInt8Images(Dataset):
    """Class-dependent random uint8 3x32x32 images (learnable), with ``targets`` and a settable ``transform``."""

    def __init__(self, n: int, classes: int, noise_seed: int) -> None:
        protos = torch.randn(classes, 3, 32, 32, generator=torch.Generator().manual_seed(0))
        self.targets = (torch.arange(n) % classes).tolist()
        noise = torch.randn(n, 3, 32, 32, generator=torch.Generator().manual_seed(noise_seed))
        images = protos[self.targets] + 0.5 * noise
        self.images = (128 + 40 * images).clamp(0, 255).to(torch.uint8).numpy()
        self.transform = None

    def __len__(self) -> int:
        return len(self.targets)

    def __getitem__(self, i: int) -> tuple[np.ndarray, int]:
        x = self.images[i]
        return (self.transform(x) if self.transform else x), self.targets[i]


def _flip(x: np.ndarray) -> np.ndarray:
    """Random horizontal flip using the torch RNG (exercises worker seeding)."""
    return np.ascontiguousarray(x[..., ::-1]) if torch.rand(()) < 0.5 else x


def _identity(x: np.ndarray) -> np.ndarray:
    return x


def _load(root: str, train: bool) -> UInt8Images:
    LOADED_SPLITS.append(train)
    return UInt8Images(480 if train else 120, 4, 1 if train else 2)


if SYNTH not in DATASETS:
    register(DatasetSpec(SYNTH, 4, 3, 32, (0.5, 0.5, 0.5), (0.25, 0.25, 0.25), _load, lambda: _flip,
                         lambda: _identity))


@pytest.fixture
def cuda() -> torch.device:
    if not torch.cuda.is_available():
        pytest.skip("needs CUDA")
    return torch.device("cuda", 0)


@pytest.fixture
def synth_cfg(tmp_path: Path) -> Config:
    """A fast resnet18 / synthetic FP config writing to ``tmp_path``."""
    return config_mod.resolve(overrides=[
        f"data.name={SYNTH}", "data.batch_size=32", "data.eval_batch_size=60", "data.num_workers=2",
        "data.val_per_class=20", "model.name=resnet18", "train.epochs=2", "train.deterministic=true",
        "train.log_every=1000", f"run.out_root={tmp_path}", "optim.lr=0.05"])
