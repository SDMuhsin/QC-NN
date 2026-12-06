"""Learning-rate schedules."""
from __future__ import annotations

import pytest
import torch

from qbench.config import SchedConfig
from qbench.engine.optim import lr_factor


def test_cosine_with_warmup() -> None:
    cfg = SchedConfig(name="cosine", warmup_epochs=1, min_lr=0.0)
    f = [lr_factor(cfg, s, 10, 5, 0.1) for s in range(50)]
    assert f[0] == pytest.approx(0.1) and f[9] == pytest.approx(1.0)
    assert f[10] == pytest.approx(1.0) and f[-1] < 0.01 and all(a >= b for a, b in zip(f[10:], f[11:]))


def test_step_and_constant() -> None:
    step = SchedConfig(name="step", milestones=[2, 4], gamma=0.1)
    assert [lr_factor(step, e * 10, 10, 6, 0.1) for e in range(6)] == pytest.approx([1, 1, 0.1, 0.1, 0.01, 0.01])
    assert lr_factor(SchedConfig(name="constant"), 37, 10, 6, 0.1) == 1.0


def test_adamax_is_available() -> None:
    from torch import nn  # noqa: PLC0415

    from qbench.config import OptimConfig  # noqa: PLC0415
    from qbench.engine.optim import build_optimizer  # noqa: PLC0415
    layer = nn.Linear(2, 2)
    opt = build_optimizer([{"params": [layer.weight], "lr": 0.5}, {"params": [layer.bias]}],
                          OptimConfig(name="adamax", lr=0.1, weight_decay=0.0))
    assert isinstance(opt, torch.optim.Adamax) and [g["lr"] for g in opt.param_groups] == [0.5, 0.1]
