"""Activation mapping for binary-activation methods on models whose binary-conv inputs come out of a ReLU.

A sign binarizer applied to a ReLU output yields {0, +1} (``torch.sign(0) = 0``), not {-1, +1}.  The binary sources
therefore put a signed activation before every binary conv (CycleBNN's ResNets: ``nn.Hardtanh``; ES-BNN / BNext:
``nn.PReLU``).  Of the benchmark models only ResNet-18 feeds its convs from ReLUs (BNext's real-valued form uses
``Hardtanh(-1.5, 1.5)``, FasterNet-T0 uses GELU, whose sign equals its input's), so only its ReLUs are swapped.
"""
from __future__ import annotations

from collections.abc import Callable

from torch import nn


def swap_resnet_relus(model: nn.Module, make: Callable[[int], nn.Module]) -> list[str]:
    """Replace every ``nn.ReLU`` of a torchvision ResNet by ``make(channels)``; returns the replaced names.

    torchvision's ResNet has one ``relu`` in the stem and one per BasicBlock (applied twice, both times to
    ``bn1.num_features`` channels); ``channels`` is the ``bn1.num_features`` of the module that owns the ReLU.
    """
    names = [name for name, module in model.named_modules() if isinstance(module, nn.ReLU)]
    for name in names:
        owner = model.get_submodule(name.rpartition(".")[0])
        model.set_submodule(name, make(owner.bn1.num_features))
    return names
