"""CycleBNN (Fontana et al., CADL @ ECCV 2024) as in the CycleBNN repository (``main.py``, ``lowbinary/bin_recu.py``).

Every target conv becomes the source's ``BinarizeConv2d`` (vendored verbatim in ``third_party/cyclebnn/bin_recu.py``):

* weights: divided by ``std / (2 sqrt 2)`` per output channel, uniformly quantized to ``num_bits`` (per-channel
  min / max), then ``sign`` with an identity straight-through gradient;
* activations: divided by their per-sample std in training, quantized to ``num_bits`` by ``QuantMeasure`` (running
  range, used in eval), then ``sign`` with the ``2 - |2x|`` approximate gradient;
* a learned per-channel scale ``alpha`` (``torch.rand`` init) on the binary conv output; the error gradient of the
  output is quantized to ``num_grad_bits`` (stochastic rounding) in the backward pass.

``num_bits`` / ``num_grad_bits`` follow the source's cyclic precision schedule (the vendored
``cyclic_adjust_precision``), set before every training step from the step index: ``num_cyclic_period`` cosine cycles
from ``bits_schedule[0]`` up to ``bits_schedule[1]`` over the whole run.  Evaluation uses the precision of the last
training step, as the source's ``validate`` does.  The precision is stored in each layer's ``num_bits`` /
``num_grad_bits`` buffers (part of the checkpoint).

Source recipe (README, CIFAR-10 and ImageNet ResNet-18 commands): AdamW, lr 1e-3, weight decay 1e-5 (the argparse
default), cosine LR to 0 over the run (``num_cyclic_annealing`` 1), no warm-up, ``--cyclic_num_bits_schedule 2 6
--cyclic_num_grad_bits_schedule 8 8 --num_cyclic_period 8 --clamping_tau no``, cross entropy, trained from scratch.

Deviations (see ``qbench/README.md``): the shared model, layer policy, batch size, data and AMP; ResNet-18's ReLUs
become ``nn.Hardtanh`` (the source ResNets' activation; a sign of a ReLU output is never -1); the source steps its
cosine schedule before the optimizer (step ``i`` uses the LR of position ``i + 1``), here step ``i`` uses position
``i``; ``--clamping_tau yes`` (a per-epoch weight-clamping schedule, unused by the README commands and a no-op in the
source, see the README's source-bug list) is not supported.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from types import SimpleNamespace
from typing import Any

import numpy as np
import torch
from torch import nn

from ...third_party.cyclebnn.bin_recu import BinarizeConv2d, calculate_qparams, quantize
from ...third_party.cyclebnn.schedule import cyclic_adjust_precision
from ..base import Method, TrainContext
from ..layers import replace_layers
from ..registry import register
from .activations import swap_resnet_relus


class CycleConv(BinarizeConv2d):
    """The source's ``BinarizeConv2d`` reading its precision from the ``num_bits`` / ``num_grad_bits`` buffers."""

    def __init__(self, conv: nn.Conv2d) -> None:
        if not isinstance(conv, nn.Conv2d):
            raise TypeError(f"CycleBNN binarizes convolutions only, got {type(conv).__name__}")
        super().__init__(conv.in_channels, conv.out_channels, conv.kernel_size, conv.stride, conv.padding,
                         conv.dilation, conv.groups, conv.bias is not None)
        self.weight.data.copy_(conv.weight.data)
        if conv.bias is not None:
            self.bias.data.copy_(conv.bias.data)
        self.register_buffer("num_bits", torch.zeros(()))  # the source's args.num_bits before the first step
        self.register_buffer("num_grad_bits", torch.zeros(()))
        self._bits = (np.float64(0.0), np.float64(0.0))

    def set_precision(self, num_bits: np.float64, num_grad_bits: np.float64) -> None:
        """Use ``num_bits`` / ``num_grad_bits`` (the schedule's numpy values, passed on unchanged as in the source)."""
        self._bits = (num_bits, num_grad_bits)
        self.num_bits.fill_(float(num_bits))
        self.num_grad_bits.fill_(float(num_grad_bits))

    def _load_from_state_dict(self, state_dict: dict[str, Any], prefix: str, *args: Any, **kwargs: Any) -> None:
        super()._load_from_state_dict(state_dict, prefix, *args, **kwargs)
        self._bits = (np.float64(self.num_bits.item()), np.float64(self.num_grad_bits.item()))

    def forward(self, input: torch.Tensor) -> torch.Tensor:  # noqa: A002  (the source's argument name)
        return super().forward(input, *self._bits)

    @torch.no_grad()
    def binarized_weight(self) -> torch.Tensor:
        """The binary kernel the forward pass convolves with (the source's weight path, ``tau`` = 1)."""
        w = self.weight
        w1 = w / (torch.sqrt(w.var([1, 2, 3], keepdim=True) + 1e-5) / 2 / np.sqrt(2))
        if self._bits[0] != 0:
            w1 = quantize(w1, qparams=calculate_qparams(w1, num_bits=self._bits[0], flatten_dims=(1, -1),
                                                        reduce_dim=None))
        return torch.sign(w1)


def cycle_layers(model: nn.Module) -> list[tuple[str, CycleConv]]:
    """``(name, layer)`` of every :class:`CycleConv`, in module order."""
    return [(n, m) for n, m in model.named_modules() if isinstance(m, CycleConv)]


@dataclass
class CycleBNNParams:
    """The source's ``--cyclic_num_bits_schedule``, ``--cyclic_num_grad_bits_schedule``, ``--num_cyclic_period``."""

    bits_schedule: list[int] = field(default_factory=lambda: [2, 6])
    grad_bits_schedule: list[int] = field(default_factory=lambda: [8, 8])
    num_cyclic_period: int = 8


@register
class CycleBNN(Method):
    """Binary weights and activations trained with a cyclic precision schedule."""

    name = "cyclebnn"
    Params = CycleBNNParams

    def __init__(self, *args: Any, **kwargs: Any) -> None:
        super().__init__(*args, **kwargs)
        p = self.params
        self._schedule = SimpleNamespace(is_cyclic_precision=True, cyclic_num_bits_schedule=p.bits_schedule,
                                         cyclic_num_grad_bits_schedule=p.grad_bits_schedule, eval_every=1,
                                         num_bits=0, num_grad_bits=0)
        self._epoch_bits: list[float] = []

    def prepare(self, model: nn.Module, stage: int) -> nn.Module:
        if self.cfg.model.name == "resnet18":
            swap_resnet_relus(model, lambda channels: nn.Hardtanh())
        return replace_layers(model, self.target_layers(model), lambda name, conv: CycleConv(conv))

    def precision(self, step: int, total_steps: int) -> tuple[np.float64, np.float64]:
        """``(num_bits, num_grad_bits)`` of training step ``step`` of ``total_steps`` (the source's schedule)."""
        cyclic_adjust_precision(self._schedule, step, int(total_steps / self.params.num_cyclic_period))
        return self._schedule.num_bits, self._schedule.num_grad_bits

    def on_epoch_start(self, ctx: TrainContext) -> None:
        self._epoch_bits = []

    def on_step_start(self, ctx: TrainContext) -> None:
        bits = self.precision(ctx.global_step, ctx.stage.epochs * ctx.steps_per_epoch)
        for _, layer in cycle_layers(ctx.model):
            layer.set_precision(*bits)
        self._epoch_bits.append(float(bits[0]))

    @torch.no_grad()
    def stats(self, model: nn.Module) -> dict[str, float]:
        """Precision in effect (current, and min / mean / max over the epoch), fraction of +1 weights, ``alpha``."""
        layers = cycle_layers(model)
        out: dict[str, float] = {"num_bits": float(layers[0][1].num_bits),
                                 "num_grad_bits": float(layers[0][1].num_grad_bits)}
        if self._epoch_bits:
            out.update(num_bits_epoch_min=min(self._epoch_bits), num_bits_epoch_max=max(self._epoch_bits),
                       num_bits_epoch_mean=float(np.mean(self._epoch_bits)))
        positive = total = 0
        for name, layer in layers:
            signs = layer.binarized_weight()
            out[f"plus_one/{name}"] = float((signs > 0).float().mean())
            positive += int((signs > 0).sum())
            total += signs.numel()
        out["plus_one"] = positive / total
        out["alpha_mean"] = float(torch.cat([layer.alpha.flatten() for _, layer in layers]).mean())
        return out
