"""Import the original experiment modules from ``./temp`` (their heavy dependencies replaced by stubs)."""
from __future__ import annotations

import importlib
import sys
import types
from types import ModuleType
from unittest import mock

import pytest

from qbench.config import REPO_ROOT

_CACHE: dict[tuple[str, str], ModuleType] = {}


class _Stub(types.ModuleType):
    """A stand-in for a package that is not installed: any attribute is a mock."""

    __path__: list[str] = []

    def __getattr__(self, name: str) -> mock.MagicMock:
        if name.startswith("__"):
            raise AttributeError(name)
        return mock.MagicMock()


def load_source(repo: str, module: str) -> ModuleType:
    """``import <module>`` with ``./temp/<repo>`` as the import root; skips the test if the clone is missing.

    Both ternary repositories are packages named ``src``; they are imported one at a time and removed from
    ``sys.modules`` afterwards (the returned module keeps its own globals).  Missing third-party imports (plotting,
    audio, tracking libraries the experiments import but our tests never use) are stubbed for the import only.
    """
    key = (repo, module)
    if key in _CACHE:
        return _CACHE[key]
    root = REPO_ROOT / "temp" / repo
    if not root.exists():
        pytest.skip(f"source clone {root} not present")
    before = set(sys.modules)
    saved = {k: sys.modules.pop(k) for k in list(sys.modules) if k == "src" or k.startswith("src.")}
    sys.path.insert(0, str(root))
    stubs: list[str] = []
    try:
        while True:
            try:
                _CACHE[key] = importlib.import_module(module)
                return _CACHE[key]
            except ModuleNotFoundError as err:
                if err.name is None or err.name.split(".")[0] == "src" or err.name in stubs:
                    raise
                sys.modules[err.name] = _Stub(err.name)
                stubs.append(err.name)
    finally:
        sys.path.remove(str(root))
        for name in [k for k in sys.modules if k not in before and (k == "src" or k.startswith("src.") or k in stubs)]:
            del sys.modules[name]
        sys.modules.update(saved)
