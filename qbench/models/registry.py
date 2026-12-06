"""Model registry.  Every model is built from plain ``nn.Conv2d`` / ``nn.Linear`` layers so that methods can swap them.

A :class:`ModelSpec` names the first conv and the final classifier (the layers the shared first/last-layer policy
keeps full precision by default), which other conv / linear layers form the quantizable body, and which modules are
the residual blocks (for block-level distillation terms and block-level method options).
"""
from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass

from torch import nn

from ..data.registry import DatasetSpec


def all_conv_linear(name: str, module: nn.Module) -> bool:
    """Default body predicate: every conv and linear layer."""
    return isinstance(module, (nn.Conv2d, nn.Linear))


@dataclass(frozen=True)
class ModelSpec:
    """``build(num_classes, in_chans, small_input)`` -> model; small_input selects the 32x32 form."""

    name: str
    build: Callable[[int, int, bool], nn.Module]
    first_layer: str  # qualified name of the first conv
    last_layer: str  # qualified name of the final classifier
    is_body_layer: Callable[[str, nn.Module], bool] = all_conv_linear
    is_block: Callable[[str, nn.Module], bool] = lambda name, module: False  # residual blocks (block-level KD terms)

    def blocks(self, model: nn.Module) -> list[str]:
        """Qualified names of the residual blocks of ``model``, in module order."""
        return [name for name, module in model.named_modules() if self.is_block(name, module)]


MODELS: dict[str, ModelSpec] = {}


def register(spec: ModelSpec) -> ModelSpec:
    """Add ``spec`` to the registry (names are unique)."""
    if spec.name in MODELS:
        raise KeyError(f"model {spec.name!r} is already registered")
    MODELS[spec.name] = spec
    return spec


def get_model_spec(name: str) -> ModelSpec:
    """Look up a registered model."""
    if name not in MODELS:
        raise KeyError(f"unknown model {name!r}; registered: {sorted(MODELS)}")
    return MODELS[name]


def build_model(name: str, data: DatasetSpec) -> nn.Module:
    """Build model ``name`` in the form that fits ``data`` (ImageNet form or small-input form, input channels)."""
    return get_model_spec(name).build(data.num_classes, data.in_chans, data.small_input)
