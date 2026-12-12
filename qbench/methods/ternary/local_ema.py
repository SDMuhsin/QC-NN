"""Per-layer EMA pruning thresholds for EMA-pTTQ: the layer owns its EMA state (no function attribute, no global).

:class:`LocalEmaLayer` is a :class:`TernaryLayer` that registers the EMA thresholds ``(ema_min, ema_max)`` as buffers
(so they travel with the model's ``state_dict`` and with ``.to`` / ``deepcopy``) and offers :meth:`prune`, the
``pruning_function_pTTQ_experimental`` of the source with that state.  The vendored rules call it as their pruning
function (``rules.pruning_function = layer.prune``).

Granularity (``ema_granularity``):

* ``layer``: scalar thresholds from the whole kernel's mean / std: the source function, with a per-layer state;
* ``channel``: one threshold pair per output channel (statistics over every dimension but 0), shape ``(C_out, 1, ...)``.

Each layer starts its EMA from its own statistics on its first call (the source's layer-id quirk is gone).
:class:`LocalEmaRules` adapts the one place in the vendored gradient code that reduces the kernel statistics to a scalar.
"""
from __future__ import annotations

from typing import Any

import torch
from torch import nn

from ...third_party.ema_pttq.rules import EmaPTTQRules
from .layer import TernaryLayer

GRANULARITIES = ("layer", "channel")


def kernel_statistics(kernel: torch.Tensor, granularity: str) -> tuple[torch.Tensor, torch.Tensor]:
    """``(mean, std)`` of ``kernel``: scalars (``layer``) or per output channel, broadcastable to it (``channel``)."""
    if granularity == "layer":
        return kernel.mean(), kernel.std()
    dims = tuple(range(1, kernel.ndim))
    return kernel.mean(dim=dims, keepdim=True), kernel.std(dim=dims, keepdim=True)


class LocalEmaRules(EmaPTTQRules):
    """:class:`EmaPTTQRules` whose threshold-factor gradients use the granularity's statistics.

    The vendored ``get_grads`` computes ``kernel.mean()`` / ``kernel.std()`` over the whole kernel, i.e. scalar
    ``delta_min`` / ``delta_max``, and sums the gradients of ``a``, ``b`` and ``alpha`` to scalars.  With per-channel
    thresholds in the forward pass those scalars would evaluate the sigmoid terms at the wrong thresholds, so in
    ``channel`` mode the same formulas are evaluated with per-channel ``delta`` and ``std`` (then summed to the scalar
    gradients of the layer's scalar ``a``, ``b``).  ``layer`` mode is the vendored code unchanged.
    """

    ema_granularity = "layer"
    ema_grad = False  # True: evaluate the a / b / alpha gradients at the layer's EMA thresholds (see LocalEmaLayer)
    ema_once = False  # True: the EMA moves once per step (in quantize); the gradient path only reads it
    ema_source: Any = None  # the owning LocalEmaLayer (set by it): holds the ema_min / ema_max buffers

    def get_grads(self, kernel_grad: torch.Tensor, kernel: torch.Tensor, w_p: torch.Tensor, w_n: torch.Tensor):
        if self.ema_grad:
            # thresholds the forward used: read before the vendored call, whose pruning call updates the EMA once more
            ema_min, ema_max = self.ema_source.ema_min.clone(), self.ema_source.ema_max.clone()
        # ema_once: the vendored call's pruning step reads the EMA without moving it (``quantize`` is the one update)
        self.ema_source.read_only = self.ema_once
        try:
            grad_fp, grad_wp, grad_wn, grad_a, grad_b, grad_alpha = super().get_grads(kernel_grad, kernel, w_p, w_n)
        finally:
            self.ema_source.read_only = False
        if self.ema_grad:
            _, std = kernel_statistics(kernel, self.ema_granularity)
            grad_a, grad_b, grad_alpha = self._threshold_grads(kernel_grad, kernel, std, ema_min, ema_max)
        elif self.ema_granularity == "channel":
            mean, std = kernel_statistics(kernel, "channel")
            grad_a, grad_b, grad_alpha = self._threshold_grads(kernel_grad, kernel, std, (mean + self.a * std).abs(),
                                                               (mean + self.b * std).abs())
        return grad_fp, grad_wp, grad_wn, grad_a, grad_b, grad_alpha

    def _threshold_grads(self, kernel_grad: torch.Tensor, kernel: torch.Tensor, std: torch.Tensor,
                         delta_min: torch.Tensor, delta_max: torch.Tensor):
        """The vendored a / b / alpha formulas (summed to scalars) at the given thresholds; ``d delta / d t = std``."""
        sigmoid, alpha = torch.nn.functional.sigmoid, self.alpha
        zero = torch.tensor([0]).float().to(self.device)
        s_min = sigmoid(alpha * (-kernel - delta_min))
        s_max = sigmoid(alpha * (kernel - delta_max))
        grad_a = (kernel_grad * (std * torch.heaviside((-kernel - delta_min).float(), zero) - std * s_min
                                 + std * delta_min * alpha * s_min * (1 - s_min))).sum()
        grad_b = (kernel_grad * (-std * torch.heaviside((kernel - delta_max).float(), zero) + std * s_max
                                 - std * delta_max * alpha * s_max * (1 - s_max))).sum()
        grad_alpha = (kernel_grad * (delta_max * (kernel - delta_max) * s_max * (1 - s_max)
                                     + delta_min * (kernel + delta_min) * s_min * (1 - s_min))).sum()
        return grad_a, grad_b, grad_alpha


class LocalEmaLayer(TernaryLayer):
    """A :class:`TernaryLayer` that owns its EMA thresholds (buffers ``ema_min``, ``ema_max``, ``ema_ready``).

    ``ema_grad=True``: the surrogate gradients of ``a``, ``b``, ``alpha`` use the EMA thresholds the forward pass used
    (the buffers as they stand when ``get_grads`` starts) instead of the raw ``|mean + t * std|`` of the current kernel;
    ``d delta / d t`` stays ``std`` (straight-through through the EMA).
    """

    def __init__(self, inner: nn.Conv2d | nn.Linear, rules: LocalEmaRules, layer_id: int, has_thresholds: bool,
                 fix_scale_sign: bool, adds_w_n: bool, granularity: str, ema_grad: bool = False,
                 ema_once: bool = False) -> None:
        super().__init__(inner, rules, layer_id, has_thresholds, fix_scale_sign, adds_w_n)
        if granularity not in GRANULARITIES:
            raise ValueError(f"ema_granularity must be one of {GRANULARITIES}, got {granularity!r}")
        self.granularity = granularity
        shape = () if granularity == "layer" else (inner.weight.shape[0],) + (1,) * (inner.weight.ndim - 1)
        device = inner.weight.device
        self.register_buffer("ema_min", torch.zeros(shape, device=device))
        self.register_buffer("ema_max", torch.zeros(shape, device=device))
        self.register_buffer("ema_ready", torch.zeros((), dtype=torch.bool, device=device))
        rules.ema_granularity = granularity
        rules.ema_grad = ema_grad
        rules.ema_once = ema_once
        self.read_only = False  # set by the rules around the gradient path when ema_once: prune does not update the EMA
        rules.ema_source = self
        rules.pruning_function = self.prune

    def prune(self, x: torch.Tensor, alpha: float, t_min: Any, t_max: Any, k: float = 1, beta: float = 0.9,
              layer_id: int = 0) -> torch.Tensor:
        """``pruning_function_pTTQ_experimental`` with this layer's EMA state (``layer_id`` is ignored)."""
        relu, sigmoid = torch.nn.ReLU(), torch.nn.Sigmoid()
        x_mean, x_std = kernel_statistics(x, self.granularity)
        with torch.no_grad():
            if not (self.read_only and bool(self.ema_ready)):
                new_min = (x_mean + t_min * x_std).abs()
                new_max = (x_mean + t_max * x_std).abs()
                if bool(self.ema_ready):
                    new_min = beta * self.ema_min + (1 - beta) * new_min
                    new_max = beta * self.ema_max + (1 - beta) * new_max
                self.ema_min.copy_(new_min)
                self.ema_max.copy_(new_max)
                self.ema_ready.fill_(True)
        delta_min, delta_max = self.ema_min.clone(), self.ema_max.clone()
        return (relu(x - k * delta_max) + k * delta_max * sigmoid(alpha * (x - k * delta_max))
                - relu(-x - k * delta_min) - k * delta_min * sigmoid(alpha * (-x - k * delta_min)))
