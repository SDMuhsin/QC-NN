"""DataLoaders: train / held-out validation for training, and the official test set for the final evaluation only.

The official test set (CIFAR / MNIST test, ImageNet val) is built only by :func:`build_test_loader`, which only the
``eval --split test`` command calls.
"""
from __future__ import annotations

import copy
from dataclasses import dataclass

import numpy as np
import torch
from torch.utils.data import DataLoader, Dataset, Subset

from ..config import DataConfig
from .device import collate_uint8
from .registry import DatasetSpec, Transform, get_dataset_spec
from .splits import digest, holdout, subsample


@dataclass
class TrainData:
    """Train / validation loaders plus split bookkeeping."""

    spec: DatasetSpec
    train: DataLoader
    val: DataLoader
    generator: torch.Generator  # drives shuffling and worker seeds; reseeded every epoch (see ``set_epoch``)
    split_info: dict[str, object]

    def set_epoch(self, seed: int, epoch: int) -> None:
        """Make epoch ``epoch``'s sample order and augmentation a function of (seed, epoch) only (exact resume)."""
        self.generator.manual_seed(seed * 100_003 + epoch)


def _with_transform(ds: Dataset, transform: Transform) -> Dataset:
    """Shallow copy of a torchvision dataset with another transform (the samples are shared)."""
    out = copy.copy(ds)
    out.transform = transform
    return out


def _loader(ds: Dataset, cfg: DataConfig, batch_size: int, train: bool,
            generator: torch.Generator | None = None) -> DataLoader:
    workers = cfg.num_workers
    # uint8 numpy batches (collate_uint8); pinning, if enabled, happens in BatchToDevice.  Non-persistent workers are
    # re-seeded from ``generator`` every epoch (exact resume).
    return DataLoader(ds, batch_size=batch_size, shuffle=train, drop_last=train, generator=generator,
                      num_workers=workers, collate_fn=collate_uint8,
                      prefetch_factor=cfg.prefetch_factor if workers > 0 else None, persistent_workers=False)


def build_train_data(cfg: DataConfig) -> TrainData:
    """Train loader (augmented, shuffled) and held-out validation loader (eval transform), both from the official
    train set."""
    spec = get_dataset_spec(cfg.name)
    base = spec.load(cfg.root, True)
    train_idx, val_idx = holdout(base.targets, cfg.val_per_class, cfg.split_seed)
    train_idx = subsample(base.targets, train_idx, cfg.train_per_class, cfg.split_seed)
    train_ds = Subset(_with_transform(base, spec.train_transform()), train_idx.tolist())
    val_ds = Subset(_with_transform(base, spec.eval_transform()), val_idx.tolist())
    gen = torch.Generator()
    info = {"train_size": len(train_idx), "val_size": len(val_idx), "val_per_class": cfg.val_per_class,
            "split_seed": cfg.split_seed, "val_digest": digest(val_idx),
            "train_per_class": cfg.train_per_class, "train_digest": digest(train_idx)}
    return TrainData(spec, _loader(train_ds, cfg, cfg.batch_size, True, gen),
                     _loader(val_ds, cfg, cfg.eval_batch_size, False), gen, info)


def unaugmented_train_loader(data: TrainData, cfg: DataConfig, n: int, batch_size: int) -> DataLoader:
    """About ``n`` training images with the eval transform, unshuffled (BatchNorm recalibration on clean training
    images): a class-balanced random subset (``max(1, n // classes)`` per class) of the training indices, a function of
    the data config's ``split_seed`` only, so every run with the same data config sees the same images.  Never touches
    the validation or test images."""
    train = data.train.dataset  # Subset(official train set with the train transform, train indices)
    base = train.dataset
    per_class = max(1, n // data.spec.num_classes)
    indices = subsample(base.targets, np.asarray(train.indices), per_class, cfg.split_seed)
    return _loader(Subset(_with_transform(base, data.spec.eval_transform()), indices.tolist()), cfg, batch_size, False)


def build_test_loader(cfg: DataConfig) -> DataLoader:
    """The official test set (ImageNet: the official val set).  For the final ``eval --split test`` only."""
    spec = get_dataset_spec(cfg.name)
    ds = _with_transform(spec.load(cfg.root, False), spec.eval_transform())
    return _loader(ds, cfg, cfg.eval_batch_size, False)
