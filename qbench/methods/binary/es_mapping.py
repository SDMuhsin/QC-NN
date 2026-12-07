"""The expand-and-shrink (ES) network of each benchmark model, built from ES-BNN's source modules.

ES-BNN (``bnext_rep_ops.py``) keeps every binary conv's weight count and widens everything else by ``rep_beta``:

* the stem conv's output is repeated ``rep_beta`` times along the channels (``firstconv3x3``);
* a binary layer with ``C_in -> C_out`` channels is ``LearnableBias(C_in * beta) -> HardSign([-1.5, 1.5]) ->
  HardBinaryConv(C_in * beta, C_out / beta) -> repeat(beta ** 2)``, i.e. a ``C_in * beta -> C_out * beta`` map whose
  binary conv has ``C_in * C_out`` weights (the sequence of every source block's ``forward``);
* every real-valued per-channel module in between (BatchNorm, PReLU, ...) works on ``beta`` times the channels;
* the classifier sees the first ``C`` channels of the widened features (``x[:, :self.final_c]``, "shrink").

``bnext_tiny`` is ES-BNN's native backbone: the source's own ``BNext(size="tiny", rep_beta=beta)`` is built.  For the
other models the ES rules above are applied to the benchmark model: target convs -> :class:`ESBinaryConv`, BatchNorms
widened, stem output repeated (:class:`RepeatChannels`), classifier input sliced (:class:`FirstChannels`), plus
model-specific widening (ResNet-18: its ReLUs become per-channel PReLUs, BNext's activation; FasterNet: the partial
conv's channel split).  The new modules use the source's initialisation (``HardBinaryConv``: ``randn * 0.001``,
``LearnableBias``: zeros) or PyTorch's default (BatchNorm, PReLU 0.25), as in the source, which trains from scratch.
"""
from __future__ import annotations

from collections.abc import Callable

import torch
from torch import nn

from ...models.bnext import STEM as BNEXT_STEM
from ...models.registry import ModelSpec
from ...models.stem import replace_conv
from ...third_party.esbnn.bnext_rep_ops import BNext, HardBinaryConv, HardSign, LearnableBias
from ...third_party.fasternet.fasternet import Partial_conv3
from ..layers import replace_layers
from .activations import swap_resnet_relus


class ESBinaryConv(nn.Module):
    """A conv's expand-and-shrink binary counterpart: the source block sequence move -> sign -> binary conv -> repeat."""

    def __init__(self, conv: nn.Conv2d, rep_beta: int) -> None:
        super().__init__()
        if not isinstance(conv, nn.Conv2d) or conv.bias is not None or conv.groups != 1 or conv.dilation != (1, 1):
            raise TypeError(f"ES-BNN binarizes dense bias-free convs, got {conv}")
        if conv.out_channels % rep_beta or conv.kernel_size[0] != conv.kernel_size[1]:
            raise ValueError(f"{conv}: out channels not divisible by rep_beta={rep_beta} or non-square kernel")
        self.rep_beta = rep_beta
        self.move = LearnableBias(conv.in_channels * rep_beta)
        self.binary_activation = HardSign(range=[-1.5, 1.5])
        self.binary_conv = HardBinaryConv(conv.in_channels * rep_beta, int(conv.out_channels / rep_beta),
                                          kernel_size=conv.kernel_size[0], stride=conv.stride[0])
        self.binary_conv.padding = conv.padding  # the source computes kernel_size // 2; equal except 2x2 / stride 2

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        x = self.move(x)
        x = self.binary_activation(x)
        x = self.binary_conv(x)
        return x.repeat(1, self.rep_beta * self.rep_beta, 1, 1)


class RepeatChannels(nn.Module):
    """``inner`` followed by the source stem's ``out.repeat(1, rep_beta, 1, 1)``."""

    def __init__(self, inner: nn.Module, rep_beta: int) -> None:
        super().__init__()
        self.inner, self.rep_beta = inner, rep_beta

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.inner(x).repeat(1, self.rep_beta, 1, 1)


class FirstChannels(nn.Module):
    """``inner`` applied to the first ``inner.in_features`` channels (the source's ``x[:, :self.final_c]``)."""

    def __init__(self, inner: nn.Linear) -> None:
        super().__init__()
        self.inner = inner

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.inner(x[:, :self.inner.in_features])


def _widen_batchnorms(model: nn.Module, rep_beta: int) -> None:
    for name, bn in [(n, m) for n, m in model.named_modules() if isinstance(m, nn.BatchNorm2d)]:
        model.set_submodule(name, nn.BatchNorm2d(bn.num_features * rep_beta, bn.eps, bn.momentum, bn.affine,
                                                 bn.track_running_stats))


def _widen_resnet(model: nn.Module, rep_beta: int) -> None:
    swap_resnet_relus(model, lambda channels: nn.PReLU(channels * rep_beta))


def _widen_fasternet(model: nn.Module, rep_beta: int) -> None:
    for module in model.modules():
        if isinstance(module, Partial_conv3):
            module.dim_conv3 *= rep_beta
            module.dim_untouched *= rep_beta


_WIDEN: dict[str, Callable[[nn.Module, int], None]] = {"resnet18": _widen_resnet, "fasternet_t0": _widen_fasternet,
                                                       "fasternet_t0_bn": _widen_fasternet}


def _es_bnext(model: nn.Module, rep_beta: int) -> nn.Module:
    """The source's ES BNext-Tiny with the benchmark model's classifier width, stem stride and input channels."""
    stem = model.get_submodule(BNEXT_STEM)
    es = BNext(num_classes=model.fc.out_features, size="tiny", rep_beta=rep_beta)
    es_stem = es.get_submodule(BNEXT_STEM)
    if es_stem.stride != stem.stride or es_stem.in_channels != stem.in_channels:
        replace_conv(es, BNEXT_STEM, stem.in_channels, 3, stem.stride[0], 1, lambda conv: None)
    return es


def expand_and_shrink(model: nn.Module, model_name: str, spec: ModelSpec, targets: list[str],
                      rep_beta: int) -> nn.Module:
    """The ES network of ``model`` (a benchmark model named ``model_name``) with binary ``targets``."""
    if model_name == "bnext_tiny":
        return _es_bnext(model, rep_beta)
    if model_name not in _WIDEN:
        raise NotImplementedError(f"no expand-and-shrink mapping for model {model_name!r}")
    if spec.first_layer in targets or spec.last_layer in targets:
        raise ValueError("ES-BNN keeps the stem conv and the classifier real-valued (as the source)")
    _WIDEN[model_name](model, rep_beta)  # before the BatchNorms: reads their (unwidened) channel counts
    _widen_batchnorms(model, rep_beta)
    replace_layers(model, targets, lambda name, conv: ESBinaryConv(conv, rep_beta))
    model.set_submodule(spec.first_layer, RepeatChannels(model.get_submodule(spec.first_layer), rep_beta))
    model.set_submodule(spec.last_layer, FirstChannels(model.get_submodule(spec.last_layer)))
    return model
