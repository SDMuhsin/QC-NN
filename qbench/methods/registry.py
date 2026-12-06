"""Method registry."""
from __future__ import annotations

from ..config import Config
from ..models.registry import ModelSpec
from .base import Method

METHODS: dict[str, type[Method]] = {}


def register(cls: type[Method]) -> type[Method]:
    """Class decorator adding a :class:`Method` subclass under ``cls.name``."""
    if not cls.name or cls.name in METHODS:
        raise KeyError(f"method name {cls.name!r} is empty or already registered")
    METHODS[cls.name] = cls
    return cls


def build_method(cfg: Config, model_spec: ModelSpec) -> Method:
    """Instantiate ``cfg.method.name``."""
    if cfg.method.name not in METHODS:
        raise KeyError(f"unknown method {cfg.method.name!r}; registered: {sorted(METHODS)}")
    return METHODS[cfg.method.name](cfg, model_spec)
