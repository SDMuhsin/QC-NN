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
"""
from __future__ import annotations

from torch import nn

from ..third_party.fasternet.fasternet import FasterNet, MLPBlock
from .registry import ModelSpec, register
from .stem import replace_conv

T0 = dict(mlp_ratio=2.0, embed_dim=40, depths=(1, 2, 8, 2), n_div=4, feature_dim=1280, patch_size=4, patch_stride=4,
          patch_size2=2, patch_stride2=2, layer_scale_init_value=0, drop_path_rate=0.0, norm_layer="BN",
          act_layer="GELU", pconv_fw_type="split_cat")
STEM = "patch_embed.proj"


def fasternet_t0(num_classes: int, in_chans: int, small_input: bool) -> nn.Module:
    """FasterNet-T0 in the ImageNet or small-input form."""
    model = FasterNet(in_chans=in_chans, num_classes=num_classes, **T0)
    if small_input:
        replace_conv(model, STEM, in_chans, 3, 1, 1, model.cls_init_weights)
    return model


register(ModelSpec("fasternet_t0", fasternet_t0, first_layer=STEM, last_layer="head",
                   is_block=lambda name, module: isinstance(module, MLPBlock)))
