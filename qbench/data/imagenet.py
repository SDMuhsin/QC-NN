"""ImageNet-1k as an ImageFolder: ``<root>/train`` (official train) and ``<root>/val`` (official val = our test).

Class folders carry the synset words of the dataset export (``imagenet_classes.txt``: WordNet id and words, one class
per line), with a word shared by two classes numbered from its second use (``crane``, ``crane2``).  Class indices
follow the sorted WordNet ids, the order of torchvision's pretrained weights; both splits must hold exactly the
1000 folders (checked).
"""
from __future__ import annotations

import os
from collections import Counter
from pathlib import Path

from torchvision.datasets import ImageFolder

from .registry import DatasetSpec, register
from .transforms import IMAGENET_MEAN, IMAGENET_STD, imagenet_eval, imagenet_train

CLASSES_FILE = Path(__file__).with_name("imagenet_classes.txt")


def class_names() -> list[str]:
    """The 1000 class folder names in class-index order: the order of the sorted WordNet ids (the file's own order is
    checked to be sorted)."""
    rows = [line.split("\t") for line in CLASSES_FILE.read_text().splitlines()]
    wnids = [wnid for wnid, _ in rows]
    if wnids != sorted(wnids):
        raise ValueError(f"{CLASSES_FILE} is not sorted by WordNet id")
    names, uses = [], Counter()
    for _, words in rows:
        uses[words] += 1
        names.append(words if uses[words] == 1 else f"{words}{uses[words]}")
    return names


class _ImageNetFolder(ImageFolder):
    """ImageFolder with the class order of :func:`class_names`."""

    def find_classes(self, directory: str) -> tuple[list[str], dict[str, int]]:
        names = class_names()
        found = sorted(e.name for e in os.scandir(directory) if e.is_dir())
        if found != sorted(names):
            raise ValueError(f"{directory}: expected the 1000 ImageNet class folders, found {len(found)} folders "
                             f"(unexpected: {sorted(set(found) - set(names))[:3]}, "
                             f"missing: {sorted(set(names) - set(found))[:3]})")
        return names, {name: i for i, name in enumerate(names)}


def _load(root: str, train: bool) -> ImageFolder:
    return _ImageNetFolder(os.path.join(root, "train" if train else "val"))


register(DatasetSpec("imagenet", 1000, 3, 224, IMAGENET_MEAN, IMAGENET_STD, _load, imagenet_train,
                     imagenet_eval))
