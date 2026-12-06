"""Distillation for every method: task loss = (1 - alpha) CE + alpha * kd_kl(student, teacher, T) [+ feature terms].

The teacher is not a submodule of the student (not in its state_dict / parameters / ``train()``), runs under
``no_grad`` and stays in eval mode.  Feature-level terms (e.g. QC's block-feature / attention matching) plug in as
:class:`FeatureTerm` objects: ``attach`` registers whatever hooks they need on both networks, and ``__call__``
returns their weighted loss after each paired forward.
"""
from __future__ import annotations

from typing import Protocol

import torch
import torch.nn.functional as F
from torch import nn

from ..config import DistillConfig
from .kd import kd_kl


class FeatureTerm(Protocol):
    """An extra distillation term computed from features captured during the student / teacher forwards."""

    name: str

    def attach(self, student: nn.Module, teacher: nn.Module) -> None:
        """Register the forward hooks this term needs."""

    def __call__(self) -> torch.Tensor:
        """The weighted loss of the last paired forward."""


class Distiller:
    """Computes the task-loss terms of one training step (plain CE when distillation is disabled)."""

    def __init__(self, cfg: DistillConfig, teacher: nn.Module | None,
                 feature_terms: list[FeatureTerm] | None = None) -> None:
        if cfg.enabled and teacher is None:
            raise ValueError("distillation is enabled but no teacher was given")
        self.cfg = cfg
        self.teacher = teacher if cfg.enabled else None
        self.feature_terms = feature_terms or []

    def attach(self, student: nn.Module) -> None:
        """Attach the feature terms to the (re)built student; the trainer calls this after every ``prepare``."""
        for term in self.feature_terms:
            term.attach(student, self.teacher)

    def losses(self, inputs: torch.Tensor, logits: torch.Tensor, targets: torch.Tensor) -> dict[str, torch.Tensor]:
        """``{"ce": ...}`` or ``{"ce": (1 - alpha) CE, "kd": alpha T^2 KL, <feature terms>}``; call inside autocast."""
        ce = F.cross_entropy(logits.float(), targets)
        if self.teacher is None:
            return {"ce": ce}
        with torch.no_grad():
            teacher_logits = self.teacher(inputs)
        a = self.cfg.alpha
        out = {"ce": (1 - a) * ce, "kd": a * kd_kl(logits, teacher_logits, self.cfg.temperature)}
        out.update({term.name: term() for term in self.feature_terms})
        return out
