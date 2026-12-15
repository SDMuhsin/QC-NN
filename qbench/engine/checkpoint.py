"""Checkpoint files: one dict with model / optimizer / scheduler / scaler / method / RNG state and progress."""
from __future__ import annotations

import os
from pathlib import Path
from typing import Any

import torch


def weights_state(model: torch.nn.Module, method: Any, stage: int, epoch: int) -> dict[str, Any]:
    """The part of a checkpoint that ``qbench eval``, ``model.init`` and ``distill.teacher`` read."""
    return {"model": model.state_dict(), "method": method.state_dict(), "stage": stage, "epoch": epoch}


def save_checkpoint(path: Path, state: dict[str, Any]) -> None:
    """Atomic save (write to a temporary file, then rename)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    torch.save(state, tmp)
    os.replace(tmp, path)


def load_checkpoint(path: str | Path) -> dict[str, Any]:
    """Load a checkpoint on the CPU (``weights_only=False``: it also holds RNG and optimizer state we wrote)."""
    return torch.load(path, map_location="cpu", weights_only=False)
