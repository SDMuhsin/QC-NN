"""Optimizers and per-step learning-rate schedules."""
from __future__ import annotations

import math
from typing import Any

import torch

from ..config import OptimConfig, SchedConfig

_ADAPTIVE = {"adam": torch.optim.Adam, "adamw": torch.optim.AdamW, "adamax": torch.optim.Adamax}


def build_optimizer(param_groups: list[dict[str, Any]], cfg: OptimConfig) -> torch.optim.Optimizer:
    """``sgd`` | ``adam`` | ``adamw`` | ``adamax`` with the configured defaults (groups may override lr / weight_decay)."""
    if cfg.name == "sgd":
        return torch.optim.SGD(param_groups, lr=cfg.lr, momentum=cfg.momentum, nesterov=cfg.nesterov,
                               weight_decay=cfg.weight_decay)
    if cfg.name in _ADAPTIVE:
        return _ADAPTIVE[cfg.name](param_groups, lr=cfg.lr, betas=tuple(cfg.betas), weight_decay=cfg.weight_decay)
    raise KeyError(f"unknown optimizer {cfg.name!r}")


def lr_factor(cfg: SchedConfig, step: int, steps_per_epoch: int, epochs: int, base_lr: float) -> float:
    """Multiplier of the base LR at optimizer step ``step`` (0-based) of a stage of ``epochs`` epochs.

    Linear warmup from 0 over ``warmup_epochs``, then ``cosine`` (to ``min_lr``), ``step`` (x ``gamma`` at each
    milestone epoch) or ``constant``.
    """
    total = epochs * steps_per_epoch
    warm = round(cfg.warmup_epochs * steps_per_epoch)
    if step < warm:
        return (step + 1) / warm
    if cfg.name == "constant":
        return 1.0
    if cfg.name == "step":
        epoch = step // steps_per_epoch
        return cfg.gamma ** sum(epoch >= m for m in cfg.milestones)
    if cfg.name == "cosine":
        progress = (step - warm) / max(1, total - warm)
        floor = cfg.min_lr / base_lr
        return floor + (1 - floor) * 0.5 * (1 + math.cos(math.pi * min(progress, 1.0)))
    raise KeyError(f"unknown schedule {cfg.name!r}")


def build_scheduler(optimizer: torch.optim.Optimizer, cfg: SchedConfig, steps_per_epoch: int,
                    epochs: int) -> torch.optim.lr_scheduler.LambdaLR:
    """Per-step :class:`LambdaLR` following :func:`lr_factor` (every group keeps its own base LR)."""
    base = optimizer.param_groups[0]["lr"]
    return torch.optim.lr_scheduler.LambdaLR(
        optimizer, lambda step: lr_factor(cfg, step, steps_per_epoch, epochs, base))
