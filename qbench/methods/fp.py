"""Full-precision baseline (also the KD teacher): the :class:`Method` defaults, no layer is replaced."""
from __future__ import annotations

from .base import Method
from .registry import register


@register
class FP(Method):
    """Full-precision training with the recipe in ``configs/method/fp.yaml``."""

    name = "fp"
