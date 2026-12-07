"""Model registry: ``resnet18``, ``bnext_tiny`` (real-valued), ``fasternet_t0`` / ``fasternet_t0_bn``; ImageNet
and small-input forms."""
from . import bnext, fasternet, resnet  # noqa: F401  (register the models)
from .registry import MODELS, ModelSpec, build_model, get_model_spec, register

__all__ = ["MODELS", "ModelSpec", "build_model", "get_model_spec", "register"]
