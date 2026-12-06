"""KD loss formula (this repo's qc18 --kd formula) and the Distiller."""
from __future__ import annotations

import pytest
import torch
import torch.nn.functional as F
from torch import nn

from qbench.config import DistillConfig
from qbench.distill import Distiller, kd_kl


def test_kd_matches_reference_formula() -> None:
    torch.manual_seed(0)
    s, t, y = torch.randn(8, 10), torch.randn(8, 10), torch.randint(0, 10, (8,))
    a, T = 0.5, 4.0
    p_t = F.softmax(t / T, 1)
    kl = (p_t * (p_t.log() - F.log_softmax(s / T, 1))).sum(1).mean()  # KL(teacher || student), batch mean
    out = Distiller(DistillConfig(enabled=True, alpha=a, temperature=T), _Fixed(t)).losses(s, s, y)
    assert torch.allclose(kd_kl(s, t, T), T * T * kl, atol=1e-6)
    assert torch.allclose(out["ce"], (1 - a) * F.cross_entropy(s, y))
    assert torch.allclose(out["kd"], a * T * T * kl, atol=1e-6)


class _Fixed(nn.Module):
    """A 'teacher' returning fixed logits."""

    def __init__(self, logits: torch.Tensor) -> None:
        super().__init__()
        self.logits = logits

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.logits


def test_disabled_is_plain_ce() -> None:
    s, y = torch.randn(4, 3), torch.tensor([0, 1, 2, 0])
    out = Distiller(DistillConfig(enabled=False), None).losses(s, s, y)
    assert out.keys() == {"ce"} and torch.allclose(out["ce"], F.cross_entropy(s, y))


def test_enabled_without_teacher_raises() -> None:
    with pytest.raises(ValueError):
        Distiller(DistillConfig(enabled=True), None)
