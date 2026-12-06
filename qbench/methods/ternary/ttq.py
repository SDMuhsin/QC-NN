"""TTQ (Zhu et al.) as in the EMA-pTTQ repository's ``experiment_TTQ.py``.

Source recipe (``parameters_files/*/*_TTQ.json``): Adamax at lr 1e-4 for every group, no weight decay, no LR
schedule, ``t`` = 0.05, quantized weights divided by their largest magnitude before every forward
(``do_normalization_weights``), fixed threshold ``delta = t * max|W|``, scales initialised to (1, 1).

Deviations: see ``qbench/README.md`` (shared first / last-layer policy, batch size, AMP, constant LR).
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Any

from ...third_party.ema_pttq.rules import TTQRules
from ..base import TrainContext
from ..registry import register
from .layer import ternary_layers
from .method import TernaryMethod, TernaryParams


@dataclass
class TTQParams(TernaryParams):
    """``t``: threshold factor; ``normalize_weights``: the source's ``do_normalization_weights``."""

    t: float = 0.05
    normalize_weights: bool = True


@register
class TTQ(TernaryMethod):
    """Trained ternary quantization with a fixed relative threshold."""

    name = "ttq"
    Params = TTQParams

    def make_rules(self) -> Any:
        rules = TTQRules()
        rules.t = self.params.t
        return rules

    def on_step_start(self, ctx: TrainContext) -> None:
        if self.params.normalize_weights:
            for _, layer in ternary_layers(ctx.model):
                layer.normalize()
