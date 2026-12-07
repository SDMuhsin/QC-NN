"""Validation holdout and loaders: sizes, determinism, disjointness, test set isolation."""
from __future__ import annotations

import dataclasses
import os
from types import SimpleNamespace

import numpy as np
import pytest
import torch
from PIL import Image
from torch.utils.data import Subset
from torchvision import transforms as T

from qbench import config as config_mod
from qbench.data import (BatchToDevice, build_test_loader, build_train_data, collate_uint8, get_dataset_spec,
                         unaugmented_train_loader)
from qbench.data.splits import holdout, subsample
from qbench.data.transforms import to_chw_uint8

from .conftest import LOADED_SPLITS


def test_holdout_is_stratified_deterministic_and_disjoint() -> None:
    targets = np.repeat(np.arange(10), 100)
    tr, va = holdout(targets, 7, seed=3)
    assert len(va) == 70 and len(tr) == 930 and not set(tr) & set(va)
    assert np.bincount(targets[va]).tolist() == [7] * 10
    tr2, va2 = holdout(targets, 7, seed=3)
    assert (va == va2).all() and (tr == tr2).all()
    assert not (holdout(targets, 7, seed=4)[1] == va).all()


def test_subsample_is_stratified_deterministic_and_inside_the_train_split() -> None:
    targets = np.repeat(np.arange(10), 100)
    tr, va = holdout(targets, 7, seed=3)
    sub = subsample(targets, tr, 20, seed=3)
    assert np.bincount(targets[sub]).tolist() == [20] * 10 and set(sub) <= set(tr) and not set(sub) & set(va)
    assert (sub == np.sort(sub)).all() and (sub == subsample(targets, tr, 20, seed=3)).all()
    assert not (subsample(targets, tr, 20, seed=4) == sub).all()
    assert subsample(targets, tr, 0, seed=3) is tr
    assert (subsample(targets, tr, 1000, seed=3) == tr).all()  # more than the class holds: keep all


def test_train_per_class_knob_changes_only_the_train_split(synth_cfg) -> None:
    full = build_train_data(synth_cfg.data)
    cfg = config_mod.from_dict(config_mod.DataConfig, {**synth_cfg.data.__dict__, "train_per_class": 30})
    sub = build_train_data(cfg)
    assert sub.split_info["train_size"] == 120 and sub.split_info["train_per_class"] == 30
    assert sub.split_info["val_digest"] == full.split_info["val_digest"]
    assert sub.split_info["train_digest"] != full.split_info["train_digest"]


def test_unaugmented_loader_is_class_balanced_deterministic_and_inside_the_train_split() -> None:
    classes, per = 20, 50  # class-sorted like ImageFolder: a prefix of the train indices would cover 2 classes
    base = SimpleNamespace(targets=np.repeat(np.arange(classes), per))
    train = Subset(base, np.arange(len(base.targets)).tolist())
    spec = SimpleNamespace(num_classes=classes, eval_transform=lambda: None)
    data = SimpleNamespace(train=SimpleNamespace(dataset=train), spec=spec)
    cfg = config_mod.DataConfig(split_seed=7, num_workers=0)

    def picked(cfg=cfg, n=100):
        return unaugmented_train_loader(data, cfg, n, 8).dataset.indices

    got = picked()
    labels, counts = np.unique(base.targets[got], return_counts=True)
    assert len(labels) == classes and (counts == 100 // classes).all()
    assert got == picked() and set(got) <= set(train.indices)
    assert picked(dataclasses.replace(cfg, split_seed=8)) != got


def test_training_never_loads_the_test_set(synth_cfg) -> None:
    LOADED_SPLITS.clear()
    data = build_train_data(synth_cfg.data)
    assert LOADED_SPLITS == [True]
    assert data.split_info["train_size"] == 400 and data.split_info["val_size"] == 80
    build_test_loader(synth_cfg.data)
    assert LOADED_SPLITS == [True, False]


@pytest.mark.parametrize("name,train,val", [("mnist", 55_000, 5_000), ("cifar10", 45_000, 5_000),
                                            ("cifar100", 45_000, 5_000), ("imagenet", 1_271_167, 10_000)])
def test_real_dataset_splits(name: str, train: int, val: int) -> None:
    cfg = config_mod.resolve(overrides=[f"data.name={name}", "data.num_workers=0"])
    if not os.path.isdir(cfg.data.root):
        pytest.skip(f"{cfg.data.root} not present")
    data = build_train_data(cfg.data)
    assert (data.split_info["train_size"], data.split_info["val_size"]) == (train, val)
    x, y = data.val.dataset[0]
    assert x.dtype == np.uint8 and x.shape == (data.spec.in_chans, data.spec.image_size, data.spec.image_size)


def test_device_normalisation_equals_torchvision(cuda: torch.device) -> None:
    """GPU normalisation of uint8 batches == torchvision ToTensor + Normalize on the CPU (to 1 ulp: CUDA division)."""
    spec = get_dataset_spec("cifar10")
    rng = np.random.default_rng(0)
    imgs = [Image.fromarray(rng.integers(0, 256, (32, 32, 3), dtype=np.uint8)) for _ in range(4)]
    ref = torch.stack([T.Normalize(spec.mean, spec.std)(T.ToTensor()(im)) for im in imgs])
    x, y = BatchToDevice(spec, cuda, channels_last=True, pin_memory=True)(
        collate_uint8([(to_chw_uint8(im), i) for i, im in enumerate(imgs)]))
    assert torch.allclose(x.cpu(), ref, rtol=0, atol=1e-6) and y.tolist() == [0, 1, 2, 3]
