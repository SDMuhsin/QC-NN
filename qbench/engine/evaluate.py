"""Evaluation loop: loss, top-1 and top-5 accuracy."""
from __future__ import annotations

import torch
import torch.nn.functional as F
from torch import nn
from torch.utils.data import DataLoader

from ..data.device import BatchToDevice
from .amp import autocast
from .metrics import RunningSums, topk_correct


@torch.no_grad()
def evaluate(model: nn.Module, loader: DataLoader, to_device: BatchToDevice, amp: str) -> dict[str, float]:
    """Mean cross-entropy loss and top-1 / top-5 accuracy (%) of ``model`` over ``loader``."""
    model.eval()
    sums = RunningSums()
    for batch in loader:
        x, y = to_device(batch)
        with autocast(amp, to_device.device):
            logits = model(x)
        top1, top5 = topk_correct(logits.float(), y)
        sums.add(len(y), loss=F.cross_entropy(logits.float(), y, reduction="sum"), acc1=100 * top1, acc5=100 * top5)
    return sums.means()
