"""Evaluate a finished run's checkpoint on the held-out validation split or the official test set."""
from __future__ import annotations

from pathlib import Path
from typing import Any

import torch

from .. import config as config_mod
from ..data import BatchToDevice, build_test_loader, build_train_data, get_dataset_spec
from ..methods import build_method
from ..models import build_model, get_model_spec
from ..results.rundir import RunDir
from .checkpoint import load_checkpoint
from .evaluate import evaluate
from .trainer import memory_format


def evaluate_checkpoint(run: RunDir, split: str, ckpt_name: str, device: torch.device) -> dict[str, Any]:
    """Rebuild the run's model (replaying the method's stages up to the checkpoint's), load ``checkpoints/<ckpt>.pt``
    with the current code and evaluate it on ``split`` (``val`` | ``test``); nothing is written."""
    cfg = config_mod.load(run.config)
    ckpt = load_checkpoint(run.checkpoints / f"{ckpt_name}.pt")
    if split == "val":
        loader = build_train_data(cfg.data).val
    elif split == "test":
        loader = build_test_loader(cfg.data)
    else:
        raise KeyError(f"unknown split {split!r} (val | test)")
    method = build_method(cfg, get_model_spec(cfg.model.name)).to(device)
    spec = get_dataset_spec(cfg.data.name)
    model = build_model(cfg.model.name, spec)
    for stage in range(ckpt["stage"] + 1):
        model = method.prepare(model, stage)
    model.load_state_dict(ckpt["model"])
    method.load_state_dict(ckpt["method"])
    model.to(device, memory_format=memory_format(cfg))
    metrics = evaluate(model, loader, BatchToDevice(spec, device, cfg.train.channels_last, cfg.data.pin_memory),
                       cfg.train.amp)
    result = {"split": split, "checkpoint": ckpt_name, "epoch": ckpt["epoch"], "stage": ckpt["stage"], **metrics,
              "method": method.stats(model)}
    return result


def evaluate_run(run_dir: Path, split: str, ckpt_name: str, device: torch.device) -> dict[str, Any]:
    """:func:`evaluate_checkpoint`, written to ``eval_<split>_<ckpt>.json``."""
    run = RunDir(run_dir)
    result = evaluate_checkpoint(run, split, ckpt_name, device)
    run.write_json(f"eval_{split}_{ckpt_name}.json", result)
    return result
