"""Layer selection under the shared first/last-layer policy, and layer replacement."""
from __future__ import annotations

from collections.abc import Callable

from torch import nn

from ..models.registry import ModelSpec


def target_layers(model: nn.Module, spec: ModelSpec, quantize_first: bool, quantize_last: bool) -> list[str]:
    """Qualified names (module order) of the conv / linear layers a method replaces.

    The body is ``spec.is_body_layer``; the first conv and the final classifier are excluded unless
    ``quantize_first`` / ``quantize_last``.
    """
    names = []
    for name, module in model.named_modules():
        if not isinstance(module, (nn.Conv2d, nn.Linear)):
            continue
        if name == spec.first_layer:
            keep = quantize_first
        elif name == spec.last_layer:
            keep = quantize_last
        else:
            keep = spec.is_body_layer(name, module)
        if keep:
            names.append(name)
    return names


def replace_layers(model: nn.Module, names: list[str], factory: Callable[[str, nn.Module], nn.Module]) -> nn.Module:
    """Replace every layer in ``names`` by ``factory(name, old_layer)``, in place."""
    for name in names:
        model.set_submodule(name, factory(name, model.get_submodule(name)))
    return model
