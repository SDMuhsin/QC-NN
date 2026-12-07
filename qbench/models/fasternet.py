"""FasterNet-T0 (Chen et al., CVPR 2023, "Run, Don't Walk") from the vendored source
``qbench.third_party.fasternet.fasternet.FasterNet`` with the hyper-parameters of the source's
``cfg/fasternet_t0.yaml`` (embed_dim 40, depths 1-2-8-2, mlp_ratio 2, n_div 4, feature_dim 1280, GELU, BN, patch
4/4, merging 2/2, no layer scale, drop_path_rate 0, ``split_cat`` partial conv).

* ImageNet form: the source network unchanged.
* Small-input form: the 4x4 stride-4 patch-embedding conv -> a 3x3 stride-1 padding-1 conv (CIFAR-style stem, like
  the small-input ResNet-18), initialised by the source's ``cls_init_weights`` (truncated normal, std 0.02).  The
  stages then run at 32 / 16 / 8 / 4 pixels.  ``in_chans`` sets the stem input channels (1 for MNIST).

Quantizable body: every conv / linear except the stem conv and the classifier ``head``; this includes the
patch-merging convs and the 1x1 ``avgpool_pre_head`` conv (num_features -> 1280).

``fasternet_t0_bn``: the same network with a ``BatchNorm2d`` after each of the 27 convs whose output no BatchNorm reads
(:func:`add_conv_batchnorms`: every partial conv, every second MLP conv, the pre-head conv), so every conv is a
conv + BatchNorm unit, as in ResNet-18 and BNext-Tiny.  The binary / ternary methods rely on that unit: their weights
are {-1, 0, 1} times at most a per-layer scale (TTQ even renormalises its kernel to max |w| = 1 every step) and the
following BatchNorm supplies the per-channel scale.  Without it, FasterNet's second MLP conv writes the unscaled
quantized sum straight into the residual stream (std ~10x the FP branch per block, growing over the 13 blocks).  The
new BatchNorms fold into their convs at inference (no extra operations).
"""
from __future__ import annotations

from torch import nn

from ..third_party.fasternet.fasternet import FasterNet, MLPBlock, Partial_conv3
from .registry import ModelSpec, register
from .stem import replace_conv

T0 = dict(mlp_ratio=2.0, embed_dim=40, depths=(1, 2, 8, 2), n_div=4, feature_dim=1280, patch_size=4, patch_stride=4,
          patch_size2=2, patch_stride2=2, layer_scale_init_value=0, drop_path_rate=0.0, norm_layer="BN",
          act_layer="GELU", pconv_fw_type="split_cat")
STEM = "patch_embed.proj"
PRE_HEAD_BN_WEIGHT = 0.1  # initial weight of fasternet_t0_bn's pre-head BatchNorm (``add_conv_batchnorms``)


def fasternet_t0(num_classes: int, in_chans: int, small_input: bool) -> nn.Module:
    """FasterNet-T0 in the ImageNet or small-input form."""
    model = FasterNet(in_chans=in_chans, num_classes=num_classes, **T0)
    if small_input:
        replace_conv(model, STEM, in_chans, 3, 1, 1, model.cls_init_weights)
    return model


def add_conv_batchnorms(model: FasterNet) -> FasterNet:
    """Insert a ``BatchNorm2d`` after every conv no BatchNorm reads: ``mlp`` -> (conv, BN, act, conv, **BN**),
    ``partial_conv3`` -> (conv, **BN**), ``avgpool_pre_head`` -> (pool, conv, **BN**, act).  The convs keep their
    positions inside the ``nn.Sequential`` of their MLP / head (an activation still directly precedes the second MLP
    conv).

    Initialisation (the source network's convs have std 0.02, so its residual branches and its pre-head output start
    small): the BatchNorm ending each residual branch (after the second MLP conv) starts with weight 0, as
    torchvision's ``zero_init_residual``, so every block starts as the identity; the pre-head BatchNorm with weight
    ``PRE_HEAD_BN_WEIGHT`` (0 would block every body gradient at the first step); the partial-conv BatchNorm, which
    feeds the normalised first MLP conv, with PyTorch's 1.  FP CIFAR-10, 5 epochs (source network: 61.4 %): all
    weights 1: 47.8 %; residual 0, pre-head 1: 52.4 %; residual 0, pre-head 0 / 0.01 / 0.1: 65.1 / 65.1 / 65.8 %."""
    for module in list(model.modules()):
        if isinstance(module, MLPBlock):
            module.mlp.append(_bn(module.dim, 0.0))
        elif isinstance(module, Partial_conv3):
            module.partial_conv3 = nn.Sequential(module.partial_conv3, nn.BatchNorm2d(module.dim_conv3))
    pool, conv, act = model.avgpool_pre_head
    model.avgpool_pre_head = nn.Sequential(pool, conv, _bn(conv.out_channels, PRE_HEAD_BN_WEIGHT), act)
    return model


def _bn(channels: int, weight: float) -> nn.BatchNorm2d:
    bn = nn.BatchNorm2d(channels)
    nn.init.constant_(bn.weight, weight)
    return bn


def fasternet_t0_bn(num_classes: int, in_chans: int, small_input: bool) -> nn.Module:
    """FasterNet-T0 with a BatchNorm after every conv (module docstring)."""
    return add_conv_batchnorms(fasternet_t0(num_classes, in_chans, small_input))


def _is_block(name: str, module: nn.Module) -> bool:
    return isinstance(module, MLPBlock)


register(ModelSpec("fasternet_t0", fasternet_t0, first_layer=STEM, last_layer="head", is_block=_is_block))
register(ModelSpec("fasternet_t0_bn", fasternet_t0_bn, first_layer=STEM, last_layer="head", is_block=_is_block))
