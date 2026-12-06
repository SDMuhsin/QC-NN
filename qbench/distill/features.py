"""Block-level distillation terms shared by every method (``distill.feature_weight``, ``distill.attention_weight``).

Ported from this repository's QC recipe, ``qc18b/distill.py`` (``--fkd BETA``, ``--atkd B``); neither term is part of
QC's final recipe (``qc18b/final_bin.sh``), so both default to off for every method.  With ``s_k`` / ``t_k`` the
output of residual block ``k`` (``ModelSpec.blocks``, module order) of the student / teacher on the same batch:

* feature: ``BETA * mean_k MSE(s_k / r_k, t_k / r_k)``, ``r_k = rms(t_k)`` over the batch tensor (fp32);
* attention: ``B * mean_k mean_images mean_positions (q(s_k) - q(t_k))^2`` with the larq_zoo attention map
  ``q = qc18b.distill.att`` (channel mean of ``a^2``, flattened, divided by its per-image maximum; fp32).

The source compares the pre-ReLU block outputs of its pre-activation QC student and teacher.  Here each network's
blocks are compared as they are: the student's block outputs follow the student's wiring (QC's pre-activation
ResNet-18 of stage 2 emits pre-ReLU sums, the FP teacher's torchvision blocks post-ReLU ones).
"""
from __future__ import annotations

from collections.abc import Callable

import torch
import torch.nn.functional as F
from torch import nn
from torch.utils.hooks import RemovableHandle

from qc18b.distill import att

from ..config import DistillConfig
from ..models.registry import ModelSpec


class BlockTerm:
    """Captures the block outputs of the student's training forward and of the teacher's forward (forward hooks)."""

    name = ""

    def __init__(self, weight: float, blocks: list[str]) -> None:
        if not blocks:
            raise ValueError(f"distillation term {self.name!r} needs a model with residual blocks (ModelSpec.is_block)")
        self.weight = weight
        self.blocks = blocks
        self._student: dict[str, torch.Tensor] = {}
        self._teacher: dict[str, torch.Tensor] = {}
        self._handles: list[RemovableHandle] = []

    def attach(self, student: nn.Module, teacher: nn.Module) -> None:
        """(Re-)register the hooks; called after every structural change of the student."""
        for handle in self._handles:
            handle.remove()
        self._handles = [self._hook(student, name, self._student, train_only=True) for name in self.blocks]
        self._handles += [self._hook(teacher, name, self._teacher, train_only=False) for name in self.blocks]

    @staticmethod
    def _hook(model: nn.Module, name: str, store: dict[str, torch.Tensor], train_only: bool) -> RemovableHandle:
        def capture(module: nn.Module, inputs: tuple[torch.Tensor, ...], output: torch.Tensor) -> None:
            if not train_only or (module.training and torch.is_grad_enabled()):
                store[name] = output

        return model.get_submodule(name).register_forward_hook(capture)

    def pairs(self) -> list[tuple[torch.Tensor, torch.Tensor]]:
        """(student, teacher) block outputs of the last paired forward, in block order; clears the capture."""
        missing = [n for n in self.blocks if n not in self._student or n not in self._teacher]
        if missing:
            raise RuntimeError(f"{self.name}: no captured output for blocks {missing}")
        out = [(self._student[n], self._teacher[n].detach()) for n in self.blocks]
        self._student.clear()
        self._teacher.clear()
        return out

    def __call__(self) -> torch.Tensor:
        return self.weight * self.loss(self.pairs())

    def loss(self, pairs: list[tuple[torch.Tensor, torch.Tensor]]) -> torch.Tensor:
        """The unweighted term over the block pairs."""
        raise NotImplementedError


class BlockFeatureTerm(BlockTerm):
    """``mean_k MSE(s_k / r_k, t_k / r_k)``, ``r_k = rms(t_k)`` (qc18b.distill ``--fkd``)."""

    name = "feat"

    def loss(self, pairs: list[tuple[torch.Tensor, torch.Tensor]]) -> torch.Tensor:
        mse = []
        for s, t in pairs:
            s, t = s.float(), t.float()
            r = t.pow(2).mean().sqrt()
            mse.append(F.mse_loss(s / r, t / r))
        return torch.stack(mse).mean()


class BlockAttentionTerm(BlockTerm):
    """``mean_k mean((q(s_k) - q(t_k))^2)`` with the larq_zoo attention map ``q`` (qc18b.distill ``--atkd``)."""

    name = "att"

    def loss(self, pairs: list[tuple[torch.Tensor, torch.Tensor]]) -> torch.Tensor:
        return torch.stack([(att(s) - att(t)).pow(2).mean(1).mean() for s, t in pairs]).mean()


_TERMS: dict[str, tuple[type[BlockTerm], Callable[[DistillConfig], float]]] = {
    "feat": (BlockFeatureTerm, lambda cfg: cfg.feature_weight),
    "att": (BlockAttentionTerm, lambda cfg: cfg.attention_weight),
}


def build_feature_terms(cfg: DistillConfig, spec: ModelSpec, model: nn.Module) -> list[BlockTerm]:
    """The enabled block-level terms (weight > 0) for ``model``'s residual blocks."""
    terms = []
    for cls, weight in _TERMS.values():
        if weight(cfg) > 0:
            if not cfg.enabled:
                raise ValueError("distill.feature_weight / attention_weight need distill.enabled=true (a teacher)")
            terms.append(cls(weight(cfg), spec.blocks(model)))
    return terms
