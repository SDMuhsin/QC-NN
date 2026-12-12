"""EMA-pTTQ (default): pTTQ with EMA-smoothed pruning thresholds owned by each layer.

Same recipe, ``alpha``, ``k``, ``beta``, learned threshold factors ``(a, b)`` and scales as the source-faithful
:mod:`.ema_pttq_global` (``ema_pttq_global``), except:

* the EMA state is held by each quantized layer as buffers (:class:`LocalEmaLayer`): no function attribute, no module
  global, so two models in one process never share state, and it is checkpointed with the model's ``state_dict``
  (no method-level state; a fresh ``prepare`` builds fresh layers = reset);
* every layer initialises its EMA from its own statistics on its first call (``ema_pttq_global`` starts layer 0's EMA
  from a blend of all layers, because the source's initial quantization uses layer id 0 for every layer);
* ``ema_granularity``: ``layer`` (default; scalar thresholds, the source's math) or ``channel`` (one threshold pair per
  output channel);
* ``ema_once`` (default on): the EMA is updated once per step, in quantize; the gradient path reads it, so its masks
  equal the forward's (``ema_pttq_global`` updates twice per step);
* ``ema_grad`` (default off): the ``a`` / ``b`` / ``alpha`` gradients are evaluated at the EMA thresholds the forward
  uses instead of the raw statistics.

``k`` is the per-task sparsity knob (default 1.0).  Measured (bnext_tiny, 10 epochs): k = 0.7 on CIFAR-100 beat pTTQ by
+0.35 pp at sparsity 0.485 vs 0.429; k = 0.55 on CIFAR-10 tied at sparsity 0.368 vs 0.320.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Any

from torch import nn

from ..layers import replace_layers
from ..registry import register
from .ema_pttq_global import EmaPTTQGlobalParams
from .local_ema import GRANULARITIES, LocalEmaLayer, LocalEmaRules
from .pttq import PTTQ
from ...third_party.ema_pttq import model_compression


@dataclass
class EmaPTTQParams(EmaPTTQGlobalParams):
    """EMA-pTTQ parameters plus the EMA granularity, gradient and update-count switches."""

    ema_granularity: str = "layer"
    ema_grad: bool = False  # a / b / alpha gradients at the EMA thresholds the forward uses (not the raw statistics)
    ema_once: bool = True  # one EMA update per step (in quantize); the gradient path reads the EMA, masks = forward's

    def __post_init__(self) -> None:
        if self.ema_granularity not in GRANULARITIES:
            raise ValueError(f"ema_granularity must be one of {GRANULARITIES}, got {self.ema_granularity!r}")


@register
class EmaPTTQ(PTTQ):
    """Pruned TTQ with per-layer (or per-channel) exponential-moving-average pruning thresholds."""

    name = "ema_pttq"
    Params = EmaPTTQParams

    def make_rules(self) -> Any:
        rules = self.configure(LocalEmaRules())
        rules.beta = self.params.beta
        rules.pruning_function_type = "experimental"
        rules.pruning_function = model_compression.pruning_function_pTTQ_experimental  # replaced by the layer's own
        return rules

    def prepare(self, model: nn.Module, stage: int) -> nn.Module:
        ids = iter(range(len(self.target_layers(model))))
        return replace_layers(model, self.target_layers(model),
                              lambda name, inner: LocalEmaLayer(inner, self.make_rules(), next(ids), self.has_thresholds,
                                                                self.params.fix_scale_sign, self.adds_w_n,
                                                                self.params.ema_granularity, self.params.ema_grad,
                                                                self.params.ema_once))
