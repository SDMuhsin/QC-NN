"""MNIST (torchvision raw files under ``<root>/MNIST/raw``; never downloaded)."""
from __future__ import annotations

from torchvision.datasets import MNIST

from .registry import DatasetSpec, register
from .transforms import MNIST_MEAN, MNIST_STD, mnist_eval


def _load(root: str, train: bool) -> MNIST:
    return MNIST(root, train=train, download=False)


register(DatasetSpec("mnist", 10, 1, 32, MNIST_MEAN, MNIST_STD, _load, mnist_eval, mnist_eval))
