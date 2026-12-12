"""EMA-pTTQ with the EMA thresholds owned by each layer (and optionally per output channel).

As ``ema_pttq`` (same recipe, ``alpha``, ``k``, ``beta``, learned threshold factors ``(a, b)``, scales), except:

* the EMA state is held by each quantized layer as buffers (:class:`LocalEmaLayer`): no function attribute, no module
  global, so two models in one process never share state, and it is checkpointed with the model's ``state_dict``
  (no method-level state; a fresh ``prepare`` builds fresh layers = reset);
* every layer initialises its EMA from its own statistics on its first call (``ema_pttq`` starts layer 0's EMA from a
  blend of all layers, because the source's initial quantization uses layer id 0 for every layer);
* ``ema_granularity``: ``layer`` (scalar thresholds, the source's math) or ``channel`` (default: one threshold pair per
  output channel).
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Any

from torch import nn

from ..layers import replace_layers
from ..registry import register
from .ema_pttq import EmaPTTQParams
from .local_ema import GRANULARITIES, LocalEmaLayer, LocalEmaRules
from .pttq import PTTQ
from ...third_party.ema_pttq import model_compression


@dataclass
class EmaPTTQLocalParams(EmaPTTQParams):
    """EMA-pTTQ parameters plus the EMA granularity (``method.params.ema_granularity``)."""

    ema_granularity: str = "channel"
    ema_grad: bool = False  # a / b / alpha gradients at the EMA thresholds the forward uses (not the raw statistics)
    ema_once: bool = False  # one EMA update per step (in quantize); the gradient path reads the EMA, masks = forward's

    def __post_init__(self) -> None:
        if self.ema_granularity not in GRANULARITIES:
            raise ValueError(f"ema_granularity must be one of {GRANULARITIES}, got {self.ema_granularity!r}")


@register
class EmaPTTQLocal(PTTQ):
    """Pruned TTQ with per-layer (or per-channel) exponential-moving-average pruning thresholds."""

    name = "ema_pttq_local"
    Params = EmaPTTQLocalParams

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


@dataclass
class EmaPTTQLocalLayerParams(EmaPTTQLocalParams):
    """As :class:`EmaPTTQLocalParams` with scalar (per-layer) thresholds by default."""

    ema_granularity: str = "layer"


@register
class EmaPTTQLocalLayer(EmaPTTQLocal):
    """``ema_pttq_local`` with ``ema_granularity=layer`` as the default: a distinct method name, hence a distinct run
    directory in a grid that compares the two granularities (``method.params.ema_granularity`` still overrides)."""

    name = "ema_pttq_local_layer"
    Params = EmaPTTQLocalLayerParams


@dataclass
class EmaPTTQLocalLayerEmaGradParams(EmaPTTQLocalLayerParams):
    """As :class:`EmaPTTQLocalLayerParams` with ``ema_grad`` on by default."""

    ema_grad: bool = True


@register
class EmaPTTQLocalLayerEmaGrad(EmaPTTQLocalLayer):
    """``ema_pttq_local_layer`` with ``ema_grad=True``: threshold learning evaluated at the EMA thresholds of the
    forward pass; a distinct method name, hence a distinct run directory."""

    name = "ema_pttq_local_layer_emagrad"
    Params = EmaPTTQLocalLayerEmaGradParams


@dataclass
class EmaPTTQLocalLayerOnceParams(EmaPTTQLocalLayerParams):
    """As :class:`EmaPTTQLocalLayerParams` with ``ema_once`` on by default."""

    ema_once: bool = True


@register
class EmaPTTQLocalLayerOnce(EmaPTTQLocalLayer):
    """``ema_pttq_local_layer`` with ``ema_once=True`` (one EMA update per step); a distinct method name and run dir."""

    name = "ema_pttq_local_layer_once"
    Params = EmaPTTQLocalLayerOnceParams
