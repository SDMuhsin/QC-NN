"""pTTQ as in the EMA-pTTQ repository's ``experiment_pTTQ.py`` (pruned TTQ with learned threshold factors).

Source recipe (``parameters_files/*/*_pTTQ.json``, ResNet entries): Adamax, lr 5e-6 for weights, scales and
thresholds, no weight decay, no LR schedule, ``pruning_function_type`` = ``manessi_asymmetric_pTTQ``
(``pruning_function_pTTQ``), ``alpha`` = 1e4, ``init_x`` = ``init_y`` = 1, ``k`` = 1, scales initialised to (1, 1),
alpha not optimised.  The threshold factors ``(a, b)`` of every layer are learned: ``delta = |mean + a * std|``.

The ImageNet-ConvNeXt entries use lr 1e-4 and ``smart_initial_scales``; ConvNeXt has no BatchNorm, which is what
that option is for, so the BatchNorm models of this benchmark keep the ResNet recipe (``smart_initial_scales`` is
available as a parameter).
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Any

from ...config import OptimConfig
from ...third_party.ema_pttq.model_compression import pruning_function_pTTQ
from ...third_party.ema_pttq.rules import PTTQRules
from ..registry import register
from .method import TernaryMethod, TernaryParams


@dataclass
class PTTQParams(TernaryParams):
    """The source's ``alpha``, ``init_x``, ``init_y``, ``k``, ``lr_thresh`` and ``smart_initial_scales``."""

    alpha: float = 1e4
    init_x: float = 1.0
    init_y: float = 1.0
    k: float = 1.0
    lr_thresholds: float = 0.0  # 0 -> optim.lr
    smart_initial_scales: bool = False


@register
class PTTQ(TernaryMethod):
    """Pruned trained ternary quantization."""

    name = "pttq"
    Params = PTTQParams
    has_thresholds = True

    def lr_thresholds(self, optim: OptimConfig) -> float:
        return self.params.lr_thresholds or optim.lr

    def configure(self, rules: Any) -> Any:
        """Set the attributes the source's ``__init__`` sets (shared with EMA-pTTQ)."""
        p = self.params
        rules.alpha, rules.k, rules.init_x, rules.init_y = p.alpha, p.k, p.init_x, p.init_y
        rules.parameters_exp = {"smart_initial_scales": p.smart_initial_scales}
        return rules

    def make_rules(self) -> Any:
        rules = self.configure(PTTQRules())
        rules.pruning_function_type = "manessi_asymmetric_pTTQ"
        rules.pruning_function = pruning_function_pTTQ
        return rules
