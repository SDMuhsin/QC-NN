"""The QC conv of the benchmark: this repository's ``qc18.qcconv.QCConv2d`` replacing a model's ``nn.Conv2d``.

``QCConv`` *is* a ``QCConv2d`` (signed, block size ``b``, at most two shifts per ``b x b`` block, latent ``theta`` with
the hard projection, STE / Gibbs estimator, stored hard coefficients ``v`` used in eval mode, ``refresh``), built from
the geometry of the replaced conv.  Additions, both needed only by models whose layers the source never had:

* **Output channels not a multiple of b** (FasterNet-T0's 10- and 20-channel partial convs): ``QCConv2d`` requires
  ``cout % b == 0``, so the QC matrix gets ``cin_pad(cout, b)`` rows (``qc.structure`` pads input channels the same
  way) and the conv uses its first ``cout`` rows.  The extra rows' latents start at 0 and get no gradient.
* **A BatchNorm after every QC conv** (:func:`qc_unit`).  The source's unit is ``ConvBN`` (``qc18.model``): the
  BatchNorm is the per-output-channel scale (and bias) of the QC weight ``{-1, 0, 1} x scale``, and the {0, 1}
  activations need no scale of their own because of it.  Convs whose output no BatchNorm reads (``fasternet_t0``'s
  partial conv, second MLP conv and pre-head conv: 27 convs; ``fasternet_t0_bn`` has these BatchNorms) get one.  A bare learnable scale instead is unstable: on MNIST
  FasterNet-T0, stage 2 (binary inputs, SGD lr 0.1) grew the scale of the first block's second MLP conv 0.74 -> 229
  within 160 steps and the residual stream ~100x (val 36-47 %); its gradient is the correlation with an
  un-normalised integer sum.

Initialisation from the replaced conv's weight ``W`` (the FP checkpoint, ``model.init``) is the source's own
initialisation (``QCConv2d.__init__``, ``qinit_scale="unit"``) applied to ``W`` instead of a fresh Kaiming draw:
``theta = circulant_projection(W) / std``, ``v = hard(theta)``.
"""
from __future__ import annotations

from collections.abc import Callable
from typing import Any

import torch
import torch.nn.functional as F
from torch import nn

from qc.structure import cin_pad, decompose, expand, from_matrix
from qc18.qcconv import QCConv2d


class QCConv(QCConv2d):
    """``QCConv2d`` (signed) with the geometry and initial weight of ``conv``; see the module docstring."""

    def __init__(self, conv: nn.Conv2d, b: int, estimator: str, tau: float) -> None:
        k = conv.kernel_size[0]
        if (conv.groups != 1 or conv.dilation != (1, 1) or conv.kernel_size != (k, k) or conv.bias is not None
                or conv.padding_mode != "zeros"):
            raise ValueError(f"QC conv needs groups 1, dilation 1, a square kernel, no bias, zero padding: {conv}")
        super().__init__(conv.in_channels, cin_pad(conv.out_channels, b), k, conv.stride, conv.padding,
                         mode="signed", b=b, estimator=estimator, tau=tau)
        self.out_channels = conv.out_channels
        self.to(conv.weight.device)
        self.init_from(conv.weight)

    @torch.no_grad()
    def init_from(self, weight: torch.Tensor) -> None:
        """theta / v from ``weight`` (the source's projection + unit-std init)."""
        rows = self.cout - self.out_channels
        w = F.pad(weight.detach().float(), (0, 0, 0, 0, 0, 0, 0, rows))
        theta = self.circulant_projection(w, self.b)
        self.theta.copy_(theta / theta.std())
        self.refresh()

    def get_weight(self) -> torch.Tensor:
        return super().get_weight()[: self.out_channels]

    def extra_repr(self) -> str:
        pad = f", out_channels={self.out_channels}" if self.out_channels != self.cout else ""
        return super().extra_repr() + pad


def qc_unit(conv: nn.Conv2d, b: int, estimator: str, tau: float, has_bn: bool) -> nn.Module:
    """The QC replacement of ``conv``: ``QCConv``, followed by a new ``BatchNorm2d`` unless one already reads ``conv``'s
    output (``has_bn``)."""
    layer = QCConv(conv, b, estimator, tau)
    if has_bn:
        return layer
    return nn.Sequential(layer, nn.BatchNorm2d(conv.out_channels, device=conv.weight.device))


def qc_layers(model: nn.Module) -> list[tuple[str, QCConv]]:
    """``(name, layer)`` of every QC conv of ``model``, in module order."""
    return [(name, m) for name, m in model.named_modules() if isinstance(m, QCConv)]


@torch.no_grad()
def qc_proof(layer: QCConv) -> dict[str, Any]:
    """Prove that the weight ``layer`` uses in eval mode is QC (the steps of ``qc18b.verify_bin.fold_conv``).

    1. ``M`` = the stored hard matrix (incl. zero-padded input columns and padded output rows), integer, fp64;
    2. ``C = qc.structure.decompose(M, b, signed=True)``: every ``b x b`` block is a sum of at most two distinct
       cyclic shifts with coefficients in {-1, 0, 1} (raises ``ValueError`` otherwise);
    3. ``expand(C) == M`` (exact re-expansion);
    4. the eval-mode weight equals ``from_matrix(M)`` (first ``out_channels`` rows); the per-channel scale is the
       BatchNorm that follows (folded as in ``qc18b.verify_bin``).

    Raises on failure; returns the coefficient counts.
    """
    m = layer.matrix().double()
    if not torch.equal(m, m.round()):
        raise AssertionError("QC matrix is not integer")
    c = decompose(m, layer.b, signed=True)
    if not torch.equal(expand(torch.as_tensor(c, dtype=torch.float64, device=m.device), layer.b), m):
        raise AssertionError("re-expansion differs from the matrix")
    was_training = layer.training
    layer.eval()
    used = layer.get_weight().double()
    layer.train(was_training)
    hard = from_matrix(m, layer.cin, layer.k, layer.b)[: layer.out_channels]
    if not torch.equal(used, hard):
        raise AssertionError("the layer's weight differs from the QC matrix")
    nonzero = (c != 0).sum(-1)
    return {"coefs": c.size, "nonzero_coefs": int((c != 0).sum()), "blocks": nonzero.size,
            "nonzero_blocks": int((nonzero > 0).sum()), "max_shifts": int(nonzero.max())}


@torch.no_grad()
def convs_read_by_batchnorm(model: nn.Module, names: list[str], in_chans: int, size: int = 64) -> set[str]:
    """The convs in ``names`` whose output is the input of a BatchNorm (one eval-mode forward of a dummy batch)."""
    outputs: dict[int, tuple[str, torch.Tensor]] = {}  # id -> (name, tensor); the tensor keeps the id unique
    read: set[str] = set()

    def conv_hook(name: str) -> Callable[..., None]:
        return lambda module, inputs, output: outputs.__setitem__(id(output), (name, output))

    def bn_hook(module: nn.Module, inputs: tuple[torch.Tensor, ...]) -> None:
        if id(inputs[0]) in outputs:
            read.add(outputs[id(inputs[0])][0])

    handles = [model.get_submodule(n).register_forward_hook(conv_hook(n)) for n in names]
    handles += [m.register_forward_pre_hook(bn_hook) for m in model.modules()
                if isinstance(m, nn.modules.batchnorm._BatchNorm)]
    was_training = model.training
    device = next(model.parameters()).device
    try:
        model.eval()
        model(torch.zeros(2, in_chans, size, size, device=device))
    finally:
        model.train(was_training)
        for handle in handles:
            handle.remove()
    return read
