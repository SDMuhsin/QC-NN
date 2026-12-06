"""Throughput measurement of FP training: data pipeline alone, training step alone, and both together.

* ``loader``: iterate the training DataLoader (decode + augmentation + collation + host->GPU copy + normalisation),
  no model;
* ``step``: training steps (forward, CE loss, backward, optimizer) on one fixed GPU-resident batch, no data loading;
* ``e2e``: training steps fed by the loader.

The estimated epoch time is ``train images / e2e img/s``.
"""
from __future__ import annotations

import time
from collections.abc import Callable, Iterator
from typing import Any

import torch
import torch.nn.functional as F
from torch import nn

from .config import Config
from .data import BatchToDevice, TrainData, build_train_data
from .engine.amp import autocast, grad_scaler
from .engine.optim import build_optimizer
from .engine.trainer import memory_format
from .models import build_model


class _Timer:
    """Images per second over the iterations after ``warmup``."""

    def __init__(self, device: torch.device, warmup: int) -> None:
        self.device, self.warmup, self.images, self.t0 = device, warmup, 0, 0.0

    def tick(self, i: int, n: int) -> None:
        if i == self.warmup:
            torch.cuda.synchronize(self.device)
            self.t0, self.images = time.time(), 0
        self.images += n

    def rate(self) -> float:
        torch.cuda.synchronize(self.device)
        return self.images / (time.time() - self.t0)


def _gpu_batches(data: TrainData, cfg: Config, device: torch.device, count: int) -> Iterator[tuple[torch.Tensor, ...]]:
    data.set_epoch(cfg.train.seed, 0)
    to_device = BatchToDevice(data.spec, device, cfg.train.channels_last, cfg.data.pin_memory)
    for i, batch in enumerate(data.train):
        if i == count:
            return
        yield to_device(batch)


def _trainer_step(cfg: Config, data: TrainData, device: torch.device) -> Callable[[torch.Tensor, torch.Tensor], None]:
    model: nn.Module = build_model(cfg.model.name, data.spec).to(device, memory_format=memory_format(cfg)).train()
    opt = build_optimizer([{"params": list(model.parameters())}], cfg.optim)
    scaler = grad_scaler(cfg.train.amp, device)

    def step(x: torch.Tensor, y: torch.Tensor) -> None:
        with autocast(cfg.train.amp, device):
            loss = F.cross_entropy(model(x).float(), y)
        opt.zero_grad(set_to_none=True)
        scaler.scale(loss).backward()
        scaler.step(opt)
        scaler.update()

    return step


def run_bench(cfg: Config, device: torch.device, iters: int, warmup: int) -> dict[str, Any]:
    """Measure loader, step and end-to-end img/s over ``iters`` iterations after ``warmup``; estimate an epoch."""
    torch.backends.cudnn.benchmark = True
    data = build_train_data(cfg.data)
    out: dict[str, Any] = {"data": cfg.data.name, "model": cfg.model.name, "batch_size": cfg.data.batch_size,
                           "num_workers": cfg.data.num_workers, "pin_memory": cfg.data.pin_memory,
                           "channels_last": cfg.train.channels_last, "amp": cfg.train.amp, "iters": iters}
    timer = _Timer(device, warmup)
    for i, (x, _) in enumerate(_gpu_batches(data, cfg, device, warmup + iters)):
        timer.tick(i, len(x))
    out["loader_img_s"] = timer.rate()

    step = _trainer_step(cfg, data, device)
    x, y = next(_gpu_batches(data, cfg, device, 1))
    timer = _Timer(device, warmup)
    for i in range(warmup + iters):
        timer.tick(i, len(x))
        step(x, y)
    out["step_img_s"] = timer.rate()

    timer = _Timer(device, warmup)
    for i, (x, y) in enumerate(_gpu_batches(data, cfg, device, warmup + iters)):
        timer.tick(i, len(x))
        step(x, y)
    out["e2e_img_s"] = timer.rate()
    out["est_epoch_min"] = len(data.train.dataset) / out["e2e_img_s"] / 60
    return out
