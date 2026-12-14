"""Opt-in training diagnostics of the QC method (``method.params.diagnostics``): how far the network has moved from its
starting point, and how large the QC latents are."""
from __future__ import annotations

import torch
from torch import Tensor, nn

from .layer import QCConv, qc_layers


@torch.no_grad()
def main_weights(model: nn.Module) -> Tensor:
    """Every conv / linear weight of ``model`` flattened into one fp32 vector, in module order: the weight a layer uses
    in eval mode (a QC conv: its stored hard weight).  Stable across the stage-2 wiring (it adds no conv / linear)."""
    parts = []
    for module in model.modules():
        if isinstance(module, QCConv):
            was_training = module.training
            module.eval()
            parts.append(module.get_weight().detach().float().flatten())
            module.train(was_training)
        elif isinstance(module, (nn.Conv2d, nn.Linear)):
            parts.append(module.weight.detach().float().flatten())
    return torch.cat(parts)


def cosine(a: Tensor, b: Tensor) -> float:
    """Cosine similarity of two vectors (fp64 accumulation; 1 for equal vectors)."""
    a, b = a.double(), b.to(a.device).double()
    return float(a @ b / (a.norm() * b.norm()))


@torch.no_grad()
def theta_norm(model: nn.Module) -> float:
    """Global L2 norm of the QC latents ``theta`` of every QC conv."""
    return float(torch.sqrt(sum((layer.theta.double() ** 2).sum() for _, layer in qc_layers(model))))
