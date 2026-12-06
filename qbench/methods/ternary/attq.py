"""aTTQ (Vindas et al.) as in the aTTQ repository's ``experiment_aTTQ.py``.

Source recipe (``parameters_files/MNIST/mnist_aTTQ.json``): Adamax at lr 1e-3 for every group, no weight decay, no
LR schedule, thresholds ``delta_min = mean + t_min * std``, ``delta_max = mean + t_max * std`` of each layer's
full-precision weights (``t_min`` = -1, ``t_max`` = 0.5), scales initialised to (1, 1), no weight normalization.
The ESR parameter files use other ``t_min`` / ``t_max`` for other signals; the image one (MNIST) is used here.

Source bug, corrected by default (``fix_scale_sign=true``, the paper's ``{0, w_p, -w_n}``): the source quantizer
returns ``w_p * [W > delta_max] + w_n * [W < delta_min]`` (no minus sign) with ``w_n`` starting at +1, so negative
weights map to +1.  The fix gives ``w_p*a - w_n*b`` and the gradient ``-sum(b * grad)`` for ``w_n``;
``fix_scale_sign=false`` reproduces the source exactly.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Any

from ...third_party.attq.rules import ATTQRules
from ..registry import register
from .method import TernaryMethod, TernaryParams


@dataclass
class ATTQParams(TernaryParams):
    """Statistics-based thresholds (in standard deviations around the mean)."""

    t_min: float = -1.0
    t_max: float = 0.5


@register
class ATTQ(TernaryMethod):
    """Asymmetric trained ternary quantization with weight-statistics thresholds."""

    name = "attq"
    Params = ATTQParams
    adds_w_n = True

    def make_rules(self) -> Any:
        rules = ATTQRules()
        rules.t_min, rules.t_max = self.params.t_min, self.params.t_max
        return rules
