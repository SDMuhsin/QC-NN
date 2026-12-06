"""ResNet-18.

* ImageNet form: torchvision ``resnet18`` unchanged.
* Small-input form: the standard CIFAR ResNet-18 (as in kuangliu/pytorch-cifar): torchvision ``resnet18`` with a
  3x3 stride-1 stem conv and no max-pool.  This is module-for-module that CIFAR variant (BasicBlocks, 1x1-conv + BN
  projection shortcuts, 11,173,962 parameters for 10 classes).  ``in_chans`` sets the stem input channels (1 for MNIST).
"""
from __future__ import annotations

from torch import nn
from torchvision.models import resnet18 as tv_resnet18
from torchvision.models.resnet import BasicBlock

from .registry import ModelSpec, register
from .stem import replace_conv


def _tv_conv_init(conv: nn.Conv2d) -> None:
    """torchvision ResNet's conv initialisation."""
    nn.init.kaiming_normal_(conv.weight, mode="fan_out", nonlinearity="relu")


def resnet18(num_classes: int, in_chans: int, small_input: bool) -> nn.Module:
    """ResNet-18 in the ImageNet or small-input form."""
    model = tv_resnet18(num_classes=num_classes)
    if small_input:
        replace_conv(model, "conv1", in_chans, 3, 1, 1, _tv_conv_init)
        model.maxpool = nn.Identity()
    elif in_chans != 3:
        replace_conv(model, "conv1", in_chans, 7, 2, 3, _tv_conv_init)
    return model


register(ModelSpec("resnet18", resnet18, first_layer="conv1", last_layer="fc",
                   is_block=lambda name, module: isinstance(module, BasicBlock)))
