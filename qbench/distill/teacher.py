"""The frozen FP teacher: same (dataset, model) as the student, loaded from an FP checkpoint."""
from __future__ import annotations

from pathlib import Path

import torch
from torch import nn

from ..config import Config
from ..data.registry import DatasetSpec
from ..engine.checkpoint import load_checkpoint
from ..models.registry import build_model


def teacher_path(cfg: Config) -> Path:
    """``distill.teacher`` or the default ``<out_root>/<data>/<model>/<distill.teacher_run>/checkpoints/best.pt``."""
    if cfg.distill.teacher:
        return Path(cfg.distill.teacher)
    return Path(cfg.run.out_root) / cfg.data.name / cfg.model.name / cfg.distill.teacher_run / "checkpoints" / "best.pt"


def load_teacher(cfg: Config, data: DatasetSpec, device: torch.device) -> nn.Module:
    """Build the FP model, load the teacher weights (strict), freeze it and put it in eval mode."""
    path = teacher_path(cfg)
    if not path.exists():
        raise FileNotFoundError(f"teacher checkpoint {path} not found (set distill.teacher)")
    teacher = build_model(cfg.model.name, data)
    teacher.load_state_dict(load_checkpoint(path)["model"])
    teacher.requires_grad_(False)
    return teacher.to(device).eval()
