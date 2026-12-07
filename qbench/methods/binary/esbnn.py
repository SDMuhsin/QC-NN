"""ES-BNN (Shi et al. 2025, "Expanding-and-Shrinking Binary Neural Networks") as in the ESBNN repository.

The method is the ES network of ``es_mapping`` (the source's ``bnext_rep_ops.py``, used by the README command
``src/script/BNext-Tiny/..._rep_ops.sh`` through ``train_assistant_group_amp_rep_ops.py``) with BNext's binarizers:
``HardSign`` (sign forward, clipped-identity gradient on [-1.5, 1.5]) on the activations and ``HardBinaryConv``
(weights clamped to [-1.5, 1.5]; forward kernel ``(w / temperature).clamp(-1, 1)``, ``sign(w)`` once the temperature
is below 1e-7; identity straight-through gradient).

Source recipe (``--learning_rate 1e-3 --epochs 512 --weight_decay 0 --rep_beta 2``): AdamW at lr 1e-3 with two
groups, weight decay 1e-3 for all parameters except the 4-D / ``binary_conv`` ones (1e-8); timm ``CosineLRScheduler``
per epoch with a 5-epoch linear warm-up prefix from 1e-5 and ``lr_min`` 1e-7; gradient norm clipped at 5; cross
entropy without a teacher (the README run distils from EfficientNet teachers, see the shared KD toggle); trained from
scratch.

Source bug, corrected by default (the paper's method binarizes the weights): the training script's temperature
curriculum (``adjust_temperature``: x0.9 per epoch for every ``HardSign`` / ``HardBinaryConv``) checks ``isinstance``
against the classes of ``bnext.py`` while the model is built from ``bnext_rep_ops.py``, so it never matches: the
temperature stays 1 and the forward kernel of every binary conv is ``w.clamp(-1, 1)``, real-valued, for the whole run
(``fix_temperature_curriculum=false`` reproduces this, used by the source-equivalence tests). The default ``true``
applies the intended curriculum, scaled to the run length: at the start of epoch ``e`` of ``E`` the temperature is
``0.9 ** (e * curriculum_epochs / E)`` (the source's ``0.9 ** e`` over ``curriculum_epochs`` = 512 epochs).
"""
from __future__ import annotations

import dataclasses
from dataclasses import dataclass
from typing import Any

import torch
from torch import nn

from ...config import OptimConfig
from ...third_party.esbnn.bnext_rep_ops import HardBinaryConv, HardSign
from ..base import Method, Stage, TrainContext
from ..registry import register
from .es_mapping import expand_and_shrink


@dataclass
class ESBNNParams:
    """``rep_beta`` (expansion factor), the source's two weight-decay groups, warm-up and temperature curriculum."""

    rep_beta: int = 2
    weight_decay_weights: float = 1e-8  # 4-D and binary_conv parameters
    weight_decay_other: float = 1e-3
    warmup_fraction: float = 5 / 512  # the source's 5 warm-up epochs of 512, as a fraction of train.epochs
    fix_temperature_curriculum: bool = True
    temperature_decay: float = 0.9
    curriculum_epochs: int = 512


def binary_convs(model: nn.Module) -> list[tuple[str, HardBinaryConv]]:
    """``(name, layer)`` of every ``HardBinaryConv``, in module order."""
    return [(n, m) for n, m in model.named_modules() if isinstance(m, HardBinaryConv)]


@torch.no_grad()
def forward_kernel(conv: HardBinaryConv) -> torch.Tensor:
    """The kernel ``HardBinaryConv`` convolves with (its forward value; training and eval are equal)."""
    if conv.temperature < 1e-7:
        return conv.weight.sign()
    return (conv.weight / conv.temperature.clamp(min=1e-8)).clamp(-1, 1)


@register
class ESBNN(Method):
    """Expand-and-shrink binary network with BNext binarizers."""

    name = "esbnn"
    Params = ESBNNParams

    def stages(self) -> list[Stage]:
        c = self.cfg
        sched = dataclasses.replace(c.sched, warmup_epochs=self.params.warmup_fraction * c.train.epochs)
        return [Stage("main", c.train.epochs, c.optim, sched)]

    def load_init(self, model: nn.Module, state: dict[str, torch.Tensor]) -> None:
        raise ValueError("ES-BNN changes the shape of every body tensor and the source trains from scratch: "
                         "leave model.init empty")

    def prepare(self, model: nn.Module, stage: int) -> nn.Module:
        return expand_and_shrink(model, self.cfg.model.name, self.model_spec, self.target_layers(model),
                                 self.params.rep_beta)

    def param_groups(self, model: nn.Module, optim: OptimConfig) -> list[dict[str, Any]]:
        """The source's groups: 4-D or ``binary_conv`` parameters (weight decay 1e-8), all others (1e-3)."""
        weights, other = [], []
        for name, p in model.named_parameters():
            (weights if p.ndim == 4 or "binary_conv" in name else other).append(p)
        return [{"params": other, "weight_decay": self.params.weight_decay_other},
                {"params": weights, "weight_decay": self.params.weight_decay_weights}]

    def temperature(self, epoch: int, epochs: int) -> float:
        """Curriculum temperature at the start of epoch ``epoch`` of ``epochs`` (with the fix; else always 1)."""
        if not self.params.fix_temperature_curriculum:
            return 1.0
        return self.params.temperature_decay ** (epoch * self.params.curriculum_epochs / epochs)

    def on_epoch_start(self, ctx: TrainContext) -> None:
        if self.params.fix_temperature_curriculum:
            value = self.temperature(ctx.epoch, ctx.stage.epochs)
            for module in ctx.model.modules():
                if isinstance(module, (HardSign, HardBinaryConv)):
                    module.temperature.fill_(value)

    @torch.no_grad()
    def deployable(self, model: nn.Module) -> bool:
        """True once every quantized forward kernel is exactly +-1: the early curriculum epochs run a real-valued network,
        and with ``fix_temperature_curriculum=false`` (the source) no epoch is deployable."""
        return all(bool((forward_kernel(conv).abs() == 1).all()) for _, conv in binary_convs(model))

    @torch.no_grad()
    def stats(self, model: nn.Module) -> dict[str, float]:
        """Temperature, fraction of +1 / of exactly binary (+-1) forward-kernel entries per layer and overall."""
        out: dict[str, float] = {}
        positive = binary = total = 0
        layers = binary_convs(model)
        for name, conv in layers:
            kernel = forward_kernel(conv)
            out[f"plus_one/{name}"] = float((kernel > 0).float().mean())
            positive += int((kernel > 0).sum())
            binary += int((kernel.abs() == 1).sum())
            total += kernel.numel()
        out.update(plus_one=positive / total, binary_fraction=binary / total,
                   temperature=float(layers[0][1].temperature))
        return out
