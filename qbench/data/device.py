"""Batch collation in the workers and normalisation on the GPU.

Workers return numpy uint8 batches, which travel to the main process through the worker pipe (pickled), not through
``/dev/shm`` (only torch tensors use shared memory; this container's ``/dev/shm`` is 64 MB, smaller than one float
ImageNet batch).  uint8 is also 4x less host->device traffic.  :class:`BatchToDevice` then reproduces torchvision's
``ToTensor`` + ``Normalize`` (``x.float().div(255)``, ``sub_(mean).div_(std)``, the same fp32 operations in the
same order) on the GPU; results equal torchvision's CPU results to 1 ulp (CUDA division rounding).
"""
from __future__ import annotations

from collections.abc import Sequence

import numpy as np
import torch

from .registry import DatasetSpec


def collate_uint8(samples: Sequence[tuple[np.ndarray, int]]) -> tuple[np.ndarray, np.ndarray]:
    """Stack (uint8 CHW image, label) samples into (N, C, H, W) uint8 and (N,) int64 arrays."""
    return np.stack([s[0] for s in samples]), np.asarray([s[1] for s in samples], dtype=np.int64)


class BatchToDevice:
    """uint8 numpy batch -> normalised float tensor on ``device`` (optionally channels_last) + int64 targets."""

    def __init__(self, spec: DatasetSpec, device: torch.device, channels_last: bool, pin_memory: bool) -> None:
        self.device = device
        self.pin_memory = pin_memory
        self.memory_format = torch.channels_last if channels_last else torch.contiguous_format
        shape = (1, spec.in_chans, 1, 1)
        self.mean = torch.tensor(spec.mean, device=device).view(shape)
        self.std = torch.tensor(spec.std, device=device).view(shape)

    def __call__(self, batch: tuple[np.ndarray, np.ndarray]) -> tuple[torch.Tensor, torch.Tensor]:
        x, y = (torch.from_numpy(a) for a in batch)
        if self.pin_memory:
            x, y = x.pin_memory(), y.pin_memory()
        x = x.to(self.device, non_blocking=True).float().div_(255).sub_(self.mean).div_(self.std)
        return x.contiguous(memory_format=self.memory_format), y.to(self.device, non_blocking=True)
