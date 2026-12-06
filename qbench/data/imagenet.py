"""ImageNet-1k as an ImageFolder: ``<root>/train`` (official train) and ``<root>/val`` (official val = our test).

Class indices follow the sorted class-folder names; the val folder set must equal the train folder set (checked).
"""
from __future__ import annotations

import os

from torchvision.datasets import ImageFolder

from .registry import DatasetSpec, register
from .transforms import IMAGENET_MEAN, IMAGENET_STD, imagenet_eval, imagenet_train


def _load(root: str, train: bool) -> ImageFolder:
    ds = ImageFolder(os.path.join(root, "train" if train else "val"))
    if len(ds.classes) != 1000:
        raise ValueError(f"ImageNet at {root}: expected 1000 classes, found {len(ds.classes)}")
    if not train:
        train_classes = sorted(e.name for e in os.scandir(os.path.join(root, "train")) if e.is_dir())
        if train_classes != ds.classes:
            raise ValueError(f"ImageNet at {root}: val class folders differ from train class folders")
    return ds


register(DatasetSpec("imagenet", 1000, 3, 224, IMAGENET_MEAN, IMAGENET_STD, _load, imagenet_train,
                     imagenet_eval))
