"""BNext-Tiny (Guo et al. 2022, "Join the High Accuracy Club on ImageNet with A Binary Neural Network Ticket") in its
real-valued form, built from the vendored source ``qbench.third_party.bnext.bnext.BNext(size="tiny")``.

Changes to the source network (all others: none; module names and parameter shapes are the source's):

1. Every ``HardBinaryConv`` -> ``nn.Conv2d`` with the same shape / stride / padding (``kernel_size // 2``) / groups,
   no bias, PyTorch's default conv initialisation (the source's ``randn * 0.001`` init and its in-forward weight
   clamp to [-1.5, 1.5] and temperature buffer belong to the binarizer and are dropped).
2. Every ``HardSign(range=[-1.5, 1.5])`` -> ``nn.Hardtanh(-1.5, 1.5)``: the function whose gradient the source's
   straight-through estimator uses (``replace = x.clamp(*range)``), i.e. sign's real-valued counterpart.  The
   preceding ``LearnableBias`` shift is kept.  ``nn.Identity`` is not usable: the Attention blocks multiply the conv
   branch by the (unbounded) residual, so with unbounded conv inputs the activations grow quadratically per Attention
   block; after 1 FP epoch on CIFAR-10, 8 / 5000 validation images reached logits up to 6e7 in eval mode.
3. Stem: the source picks the stem stride from ``num_classes`` (2 for 1000 classes, else 1).  Here the form decides:
   stride 2 for the ImageNet form, stride 1 for the small-input form (the source's own CIFAR geometry); the stem conv
   is rebuilt (PyTorch default init, as in the source) only when its stride or input channels differ.

Quantizable body: the source's binary-conv positions (``*.binary_conv``).  The stem, the squeeze-and-excitation 1x1
convs and the classifier are real-valued in BNext and stay so.
"""
from __future__ import annotations

from torch import nn

from ..third_party.bnext.bnext import (BasicBlock, BasicBlock_No_ELM_Attention, BasicBlock_No_Extra_Design,
                                      BasicBlock_No_Infor_Recoupling, BNext, HardBinaryConv, HardSign)
from .registry import ModelSpec, register
from .stem import replace_conv

STEM = "feature.0.conv1"


def real_valued_bnext(model: nn.Module) -> nn.Module:
    """Replace BNext's binary convs / sign activations by their real-valued counterparts, in place."""
    for name, module in list(model.named_modules()):
        if isinstance(module, HardBinaryConv):
            out_ch, in_per_group, k, _ = module.shape
            model.set_submodule(name, nn.Conv2d(in_per_group * module.groups, out_ch, k, module.stride,
                                                module.padding, groups=module.groups, bias=False))
        elif isinstance(module, HardSign):
            model.set_submodule(name, nn.Hardtanh(*module.range))
    return model


def bnext_tiny(num_classes: int, in_chans: int, small_input: bool) -> nn.Module:
    """Real-valued BNext-Tiny in the ImageNet or small-input form."""
    model = real_valued_bnext(BNext(num_classes=num_classes, size="tiny"))
    stem = model.get_submodule(STEM)
    stride = 1 if small_input else 2
    if stem.stride != (stride, stride) or stem.in_channels != in_chans:
        replace_conv(model, STEM, in_chans, 3, stride, 1, lambda conv: None)
    return model


_BLOCKS = (BasicBlock, BasicBlock_No_ELM_Attention, BasicBlock_No_Infor_Recoupling, BasicBlock_No_Extra_Design)


def _is_binary_conv_position(name: str, module: nn.Module) -> bool:
    return name.endswith("binary_conv")


register(ModelSpec("bnext_tiny", bnext_tiny, first_layer=STEM, last_layer="fc",
                   is_body_layer=_is_binary_conv_position,
                   is_block=lambda name, module: isinstance(module, _BLOCKS)))
