"""Import the original experiment modules from ``./temp`` (their heavy dependencies replaced by stubs)."""
from __future__ import annotations

import ast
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


def _isolated(name: str, packages: tuple[str, ...]) -> bool:
    return name.split(".")[0] in packages


def load_source(repo: str, module: str, packages: tuple[str, ...] = ("src",)) -> ModuleType:
    """``import <module>`` with ``./temp/<repo>`` as the import root; skips the test if the clone is missing.

    The source repositories use generic top-level package names (both ternary repositories: ``src``; FSG: ``utils``,
    ``meta_utils``), listed in ``packages``; they are imported one at a time and removed from ``sys.modules``
    afterwards (the returned module keeps its own globals).  Missing third-party imports (plotting, audio, tracking
    libraries the experiments import but our tests never use) are stubbed for the import only.
    """
    key = (repo, module)
    if key in _CACHE:
        return _CACHE[key]
    root = REPO_ROOT / "temp" / repo
    if not root.exists():
        pytest.skip(f"source clone {root} not present")
    before = set(sys.modules)
    saved = {k: sys.modules.pop(k) for k in list(sys.modules) if _isolated(k, packages)}
    sys.path.insert(0, str(root))
    stubs: list[str] = []
    try:
        while True:
            try:
                _CACHE[key] = importlib.import_module(module)
                return _CACHE[key]
            except ModuleNotFoundError as err:
                if err.name is None or _isolated(err.name, packages) or err.name in stubs:
                    raise
                sys.modules[err.name] = _Stub(err.name)
                stubs.append(err.name)
    finally:
        sys.path.remove(str(root))
        for name in [k for k in sys.modules if k not in before and (_isolated(k, packages) or k in stubs)]:
            del sys.modules[name]
        sys.modules.update(saved)


def source_text(repo: str, path: str) -> str:
    """The text of ``./temp/<repo>/<path>``; skips the test if the clone is missing."""
    file = REPO_ROOT / "temp" / repo / path
    if not file.exists():
        pytest.skip(f"source clone {file} not present")
    return file.read_text()


def top_level_defs(text: str, names: list[str]) -> dict[str, str]:
    """The source text of the top-level functions / classes ``names`` of a module's ``text``."""
    lines = text.splitlines()
    return {n.name: "\n".join(lines[n.lineno - 1:n.end_lineno]) for n in ast.parse(text).body
            if isinstance(n, (ast.FunctionDef, ast.ClassDef)) and n.name in names}


def vendored_body(path: str) -> str:
    """A vendored file below its "Everything below this header is the original file." header line."""
    return (REPO_ROOT / "qbench" / "third_party" / path).read_text().split(
        "Everything below this header is the original file.\n", 1)[1]
