"""Quantization methods: the :class:`Method` interface, the registry and the implementations."""
from . import binary, fp, qc, ternary  # noqa: F401  (register the methods)
from .base import Method, Stage, StepOutput, TrainContext
from .layers import replace_layers, target_layers
from .registry import METHODS, build_method, register

__all__ = ["METHODS", "Method", "Stage", "StepOutput", "TrainContext", "build_method", "register", "replace_layers",
           "target_layers"]
