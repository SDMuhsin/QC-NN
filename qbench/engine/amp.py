"""Automatic mixed precision: ``off`` | ``fp16`` (with a GradScaler) | ``bf16``."""
from __future__ import annotations

import contextlib

import torch

DTYPES = {"fp16": torch.float16, "bf16": torch.bfloat16}


def autocast(mode: str, device: torch.device) -> contextlib.AbstractContextManager:
    """Autocast context for ``mode`` (a no-op for ``off``)."""
    if mode == "off":
        return contextlib.nullcontext()
    if mode not in DTYPES:
        raise KeyError(f"unknown amp mode {mode!r}")
    return torch.autocast(device.type, dtype=DTYPES[mode])


def grad_scaler(mode: str, device: torch.device) -> torch.amp.GradScaler:
    """GradScaler, enabled only for fp16."""
    return torch.amp.GradScaler(device.type, enabled=mode == "fp16")
