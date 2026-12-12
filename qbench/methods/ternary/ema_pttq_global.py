"""EMA-pTTQ as in the EMA-pTTQ repository's ``experiment_pTTQ_experimental.py`` (pTTQ + EMA-smoothed thresholds).

This is the source-faithful reference, kept for equivalence with the EMA-pTTQ repository; the default ``ema_pttq``
method (layer-local EMA state, :mod:`.ema_pttq`) is the one to use.

Source recipe (``parameters_files/*/*_experimental.json``, ResNet entries) and the paper's defaults: as pTTQ with
``pruning_function_type`` = ``experimental`` (``pruning_function_pTTQ_experimental``), ``k`` = 1 (``--k_override``),
``beta`` = 0.9 (``--beta``).  The pruning function keeps one EMA pair of thresholds per layer in a function attribute
(``ema_states``, keyed by the layer id) and updates it at every call: twice per step per layer (gradient, quantize).

Source quirks kept as is: the initial quantization uses layer id 0 for every layer (so layer 0's EMA state starts
as a blend of all layers' statistics), and a weight counts as non-zero when ``|pruned| > 1e-6``.

The EMA state is part of the checkpoint (``state_dict``) and is reset when the model is prepared, as the source does
at the start of every training.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Any

import torch
from torch import nn

from ...third_party.ema_pttq import model_compression
from ...third_party.ema_pttq.rules import EmaPTTQRules
from ..registry import register
from .pttq import PTTQ, PTTQParams


@dataclass
class EmaPTTQGlobalParams(PTTQParams):
    """pTTQ parameters plus the EMA decay ``beta``."""

    beta: float = 0.9


@register
class EmaPTTQGlobal(PTTQ):
    """Pruned TTQ with exponential-moving-average pruning thresholds (global function-attribute state)."""

    name = "ema_pttq_global"
    Params = EmaPTTQGlobalParams
    _device = torch.device("cpu")  # where the EMA state lives (set by ``to``)

    def make_rules(self) -> Any:
        rules = self.configure(EmaPTTQRules())
        rules.beta = self.params.beta
        rules.pruning_function_type = "experimental"
        rules.pruning_function = model_compression.pruning_function_pTTQ_experimental
        return rules

    def prepare(self, model: nn.Module, stage: int) -> nn.Module:
        if hasattr(model_compression.pruning_function_pTTQ_experimental, "ema_states"):
            del model_compression.pruning_function_pTTQ_experimental.ema_states
        return super().prepare(model, stage)

    def state_dict(self) -> dict[str, Any]:
        states = getattr(model_compression.pruning_function_pTTQ_experimental, "ema_states", {})
        return {**super().state_dict(), "ema": {i: (lo.cpu(), hi.cpu()) for i, (lo, hi) in states.items()}}

    def load_state_dict(self, state: dict[str, Any]) -> None:
        super().load_state_dict(state)
        model_compression.pruning_function_pTTQ_experimental.ema_states = {
            i: (lo.to(self._device), hi.to(self._device)) for i, (lo, hi) in state["ema"].items()}

    def to(self, device: torch.device) -> EmaPTTQGlobal:
        self._device = device
        return super().to(device)
