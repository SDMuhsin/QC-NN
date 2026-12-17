"""Which code produced a result: the commit and whether the benchmark code (``qbench/``, ``srbench/``) is uncommitted."""
from __future__ import annotations

import subprocess
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
CODE_DIRS = ("qbench", "srbench")


def _git(*args: str) -> str:
    return subprocess.run(["git", *args], cwd=REPO, check=True, capture_output=True, text=True).stdout


def dirty_files() -> list[str]:
    """Modified, staged or untracked files under ``qbench/`` and ``srbench/`` (cache directories ignored by git excluded)."""
    out = _git("status", "--porcelain", "--untracked-files=all", "--", *CODE_DIRS)
    return [line[3:] for line in out.splitlines()]


def code_version() -> dict:
    """``{"commit": HEAD, "dirty": bool, "dirty_files": [...]}`` of the benchmark code."""
    files = dirty_files()
    return {"commit": _git("rev-parse", "HEAD").strip(), "dirty": bool(files), "dirty_files": files}
