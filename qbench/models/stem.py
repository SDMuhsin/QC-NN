"""Stem-conv replacement shared by the model wrappers."""
from __future__ import annotations

from collections.abc import Callable

from torch import nn


def replace_conv(model: nn.Module, name: str, in_channels: int, kernel_size: int, stride: int, padding: int,
                 init: Callable[[nn.Conv2d], object]) -> None:
    """Replace conv ``name`` by a conv with the same output channels / bias and the given geometry, initialised by
    ``init`` (the source model's own initialisation for that layer)."""
    old = model.get_submodule(name)
    new = nn.Conv2d(in_channels, old.out_channels, kernel_size, stride, padding, bias=old.bias is not None)
    init(new)
    model.set_submodule(name, new)
