"""QC for a transformer: every ``nn.Linear`` of the decoder blocks becomes a :class:`QCLinear`.

The QC weight is the benchmark's own layer, imported: ``qbench.methods.qc.layer.QCConv`` (a ``qc18.qcconv.QCConv2d``,
signed, block size ``b``, at most two cyclic shifts per ``b x b`` block, latent ``theta``, STE, stored hard
coefficients ``v`` used in eval mode).  A linear map is the 1x1 conv of the same matrix, so the QC matrix of a
``Linear(in, out)`` is ``QCConv(Conv2d(in, out, 1))``'s ``[out, in]`` matrix, with the same projection / unit-std
initialisation ``theta = circulant_projection(W) / std``, ``v = hard(theta)`` (the ``model.init`` of the CNN
benchmark).

What the CNN pipeline gets from the BatchNorm that follows every QC conv (the per-output-channel scale of the
{-1, 0, 1} weight) a transformer has no counterpart for, so the layer carries its own learnable per-output-channel
scale ``s``: ``y = x @ (s[:, None] * Q).T``.  ``s`` starts at the least-squares fit of the pretrained row,
``s_r = <W_r, Q_r> / <Q_r, Q_r>``.  Activations stay full precision (the ``qc_a32`` variant).  Embeddings, lm_head and
norms stay full precision.
"""
from __future__ import annotations

from typing import Dict, Iterable

import torch
import torch.nn.functional as F
from torch import nn

from qbench.methods.qc.layer import QCConv

BLOCK_LINEARS = ("q_proj", "k_proj", "v_proj", "o_proj", "gate_proj", "up_proj", "down_proj")


class QCLinear(nn.Module):
    """``nn.Linear`` (no bias) whose weight is ``scale * Q`` with ``Q`` a signed QC matrix."""

    def __init__(self, linear: nn.Linear, b: int = 8, estimator: str = "ste", tau: float = 1.0) -> None:
        super().__init__()
        if linear.bias is not None:
            raise ValueError("QCLinear replaces bias-free linears only")
        out, inp = linear.weight.shape
        if out % b or inp % b:
            raise ValueError(f"QC block size {b} does not divide the linear's shape {(out, inp)}")
        w = linear.weight.detach().float()
        conv = nn.Conv2d(inp, out, 1, bias=False, device=w.device)
        conv.weight.data.copy_(w[:, :, None, None])
        self.qc = QCConv(conv, b, estimator, tau)
        del conv
        self.in_features, self.out_features = inp, out
        with torch.no_grad():
            q = self.qc.get_weight()[:, :, 0, 0]
            scale = (w * q).sum(1) / (q * q).sum(1).clamp(min=1.0)
        self.scale = nn.Parameter(scale)
        self._eval_weight: torch.Tensor | None = None

    def train(self, mode: bool = True) -> "QCLinear":
        self._eval_weight = None
        return super().train(mode)

    def _weight(self, dtype: torch.dtype) -> torch.Tensor:
        with torch.autocast("cuda", enabled=False):
            q = self.qc.get_weight()[:, :, 0, 0]
            return (self.scale.float()[:, None] * q.float()).to(dtype)

    def effective_weight(self) -> torch.Tensor:
        """The ``[out, in]`` weight the layer applies right now (fp32; eval mode: from the stored ``v``)."""
        return self._weight(torch.float32)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        if self.training:
            return F.linear(x, self._weight(x.dtype))
        if self._eval_weight is None or self._eval_weight.dtype != x.dtype:
            self._eval_weight = self._weight(x.dtype)       # eval: v and scale are fixed, so is the weight
        return F.linear(x, self._eval_weight)

    def refresh(self) -> None:
        self.qc.refresh()
        self._eval_weight = None

    def extra_repr(self) -> str:
        return f"{self.in_features}, {self.out_features}, b={self.qc.b}"


def _block_linears(model: nn.Module) -> Iterable[tuple[str, nn.Module, str, nn.Linear]]:
    for name, module in model.named_modules():
        for attr in BLOCK_LINEARS:
            child = getattr(module, attr, None)
            if isinstance(child, nn.Linear) and ".layers." in f".{name}.":
                yield f"{name}.{attr}", module, attr, child


@torch.no_grad()
def convert_to_qc(model: nn.Module, b: int = 8) -> Dict[str, float]:
    """Replace every q/k/v/o/gate/up/down ``nn.Linear`` of every decoder block by a ``QCLinear``, in place.

    Returns the coverage (weights now QC, all parameters of the original model, their ratio) and the relative
    Frobenius error ``||W - s Q|| / ||W||`` of the conversion (mean and max over the layers)."""
    total = sum(p.numel() for p in model.parameters())
    targets = list(_block_linears(model))
    if not targets:
        raise ValueError("no decoder-block linears found")
    qc_weights, rel_err = 0, []
    for _, parent, attr, linear in targets:
        qc_weights += linear.weight.numel()
        layer = QCLinear(linear, b)
        w = linear.weight.float()
        rel_err.append(float((w - layer.effective_weight()).norm() / w.norm()))
        setattr(parent, attr, layer)
    n_layers = len({n.split("layers.")[1].split(".")[0] for n, *_ in targets})
    return {"qc_linears": len(targets), "decoder_blocks": n_layers, "qc_weights": qc_weights, "total_params": total,
            "qc_fraction": qc_weights / total,
            "rel_err_mean": sum(rel_err) / len(rel_err), "rel_err_max": max(rel_err)}


def qc_linear_layers(model: nn.Module) -> list[QCLinear]:
    return [m for m in model.modules() if isinstance(m, QCLinear)]


def refresh_all(model: nn.Module) -> None:
    """Store the hard coefficients of the current latents (end of training: eval mode uses ``v``)."""
    for layer in qc_linear_layers(model):
        layer.refresh()


__all__ = ["QCLinear", "convert_to_qc", "qc_linear_layers", "refresh_all"]
