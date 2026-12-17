"""Shared lifecycle of the ternary methods: layer swap, the source's parameter groups and per-step hooks."""
from __future__ import annotations

from dataclasses import dataclass
from typing import Any, ClassVar

import torch
from torch import nn

from ...config import OptimConfig
from ..base import Method, TrainContext
from ..layers import replace_layers
from .layer import TernaryLayer, ternary_layers


@dataclass
class TernaryParams:
    """Parameters every ternary method has.  ``lr_scales`` / ``lr_thresholds`` 0 means ``optim.lr`` (the source).

    ``fix_scale_sign`` (default true = the papers' method): the sources return ``+sum(b * grad)`` as the gradient of
    ``w_n`` although their quantizer uses ``-w_n`` (aTTQ: ``+w_n``, so negatives start at +1); true sign: negated.
    ``false`` reproduces the source code exactly (used by the source-equivalence tests).
    """

    lr_scales: float = 0.0
    fix_scale_sign: bool = True


class TernaryMethod(Method):
    """Base of TTQ / pTTQ / EMA-pTTQ / aTTQ: swaps the target layers for :class:`TernaryLayer`.

    One optimizer (Adamax in every source recipe) with the source's groups: the model's other parameters, the
    quantized kernels (zero gradient, no decay), the full-precision kernels at ``optim.lr``, the scales and the
    thresholds.  Adamax updates every tensor independently, so one optimizer with groups equals the source's four.
    Per step: backward, :meth:`after_backward` converts the gradients, the optimizer steps, :meth:`on_step_end`
    recomputes the quantized kernels.
    """

    Params: ClassVar[type] = TernaryParams
    has_thresholds: ClassVar[bool] = False
    adds_w_n: ClassVar[bool] = False  # the source quantizer is ``w_p * a + w_n * b`` (aTTQ)

    @property
    def normalizes_weights(self) -> bool:
        """Whether the quantized kernels are stored divided by their largest magnitude (TTQ)."""
        return False

    def make_rules(self) -> Any:
        """A configured vendored ``*Rules`` object (one per layer: the rules hold per-layer attributes)."""
        raise NotImplementedError

    def lr_thresholds(self, optim: OptimConfig) -> float:
        """Learning rate of the threshold group (methods with thresholds); default ``optim.lr``."""
        return optim.lr

    # ------------------------------------------------------------------------------------------- structure
    def prepare(self, model: nn.Module, stage: int) -> nn.Module:
        names = self.target_layers(model)
        ids = iter(range(len(names)))
        return replace_layers(model, names,
                              lambda name, inner: TernaryLayer(inner, self.make_rules(), next(ids), self.has_thresholds,
                                           self.params.fix_scale_sign, self.adds_w_n,
                                           self.normalizes_weights))

    # ------------------------------------------------------------------------------------------- optimisation
    def param_groups(self, model: nn.Module, optim: OptimConfig) -> list[dict[str, Any]]:
        layers = [layer for _, layer in ternary_layers(model)]
        quantized = [layer.inner.weight for layer in layers]
        state = [p for layer in layers for p in (layer.weight_fp, layer.scales, layer.thresholds) if p is not None]
        claimed = {id(p) for p in quantized + state}
        no_decay = {"weight_decay": 0.0}
        groups = [{"params": [p for p in model.parameters() if p.requires_grad and id(p) not in claimed],
                   "lr": optim.lr},
                  {"params": quantized, "lr": optim.lr, **no_decay},
                  {"params": [layer.weight_fp for layer in layers], "lr": optim.lr, **no_decay},
                  {"params": [layer.scales for layer in layers], "lr": self.params.lr_scales or optim.lr, **no_decay}]
        if self.has_thresholds:
            groups.append({"params": [layer.thresholds for layer in layers], "lr": self.lr_thresholds(optim),
                           **no_decay})
        return groups

    # ------------------------------------------------------------------------------------------- hooks
    def after_backward(self, ctx: TrainContext) -> None:
        for _, layer in ternary_layers(ctx.model):
            layer.convert_grads()

    def on_step_end(self, ctx: TrainContext) -> None:
        for _, layer in ternary_layers(ctx.model):
            layer.requantize()

    def on_stage_start(self, ctx: TrainContext) -> None:
        for _, layer in ternary_layers(ctx.model):
            layer.initial_quantize()

    # ------------------------------------------------------------------------------------------- reporting
    @torch.no_grad()
    def stats(self, model: nn.Module) -> dict[str, float]:
        """Sparsity (fraction of zeros) per layer and overall, scale and threshold summaries, ternary check."""
        layers = ternary_layers(model)
        out: dict[str, float] = {}
        total = zeros = 0
        for name, layer in layers:
            weight = layer.inner.weight
            out[f"sparsity/{name}"] = layer.sparsity()
            total += weight.numel()
            zeros += int((weight == 0).sum())
        out["sparsity"] = zeros / total
        for tag, index in (("w_p", 0), ("w_n", 1)):
            values = torch.stack([layer.scales[index] for _, layer in layers])
            out.update({f"{tag}_min": float(values.min()), f"{tag}_mean": float(values.mean()),
                        f"{tag}_max": float(values.max())})
        for tag, index in (("thr_a", 0), ("thr_b", 1)):
            if self.has_thresholds:
                values = torch.stack([layer.thresholds[index] for _, layer in layers])
                out.update({f"{tag}_min": float(values.min()), f"{tag}_mean": float(values.mean()),
                            f"{tag}_max": float(values.max())})
        distinct = max(layer.distinct_values() for _, layer in layers)
        out.update({"ternary_max_distinct": float(distinct), "ternary_ok": float(distinct <= 3)})
        return out
