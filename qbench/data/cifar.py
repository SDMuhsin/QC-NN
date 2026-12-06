"""CIFAR-10 / CIFAR-100 (torchvision python-pickle batches under ``<root>``; never downloaded)."""
from __future__ import annotations

from torchvision.datasets import CIFAR10, CIFAR100

from .registry import DatasetSpec, register
from .transforms import CIFAR10_MEAN, CIFAR10_STD, CIFAR100_MEAN, CIFAR100_STD, cifar_eval, cifar_train


def _load10(root: str, train: bool) -> CIFAR10:
    return CIFAR10(root, train=train, download=False)


def _load100(root: str, train: bool) -> CIFAR100:
    return CIFAR100(root, train=train, download=False)


register(DatasetSpec("cifar10", 10, 3, 32, CIFAR10_MEAN, CIFAR10_STD, _load10, cifar_train, cifar_eval))
register(DatasetSpec("cifar100", 100, 3, 32, CIFAR100_MEAN, CIFAR100_STD, _load100, cifar_train, cifar_eval))
