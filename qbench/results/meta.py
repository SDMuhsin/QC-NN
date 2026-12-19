"""Provenance: git commit + dirty flag, software / hardware versions, command line."""
from __future__ import annotations

import platform
import re
import subprocess
import sys
from importlib import metadata
from pathlib import Path
from typing import Any

import torch

PACKAGES = ("torch", "torchvision", "numpy", "timm", "PyYAML", "pillow")


def git_info(repo: Path) -> dict[str, Any]:
    """HEAD commit and whether the work tree has uncommitted changes (``None`` outside a git checkout)."""
    def run(*args: str) -> str:
        return subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True, check=True).stdout

    try:
        return {"commit": run("rev-parse", "HEAD").strip(), "dirty": bool(run("status", "--porcelain").strip())}
    except (OSError, subprocess.CalledProcessError):
        return {"commit": None, "dirty": None}


def dirty_files(repo: Path, subdir: str) -> list[str]:
    """Modified, staged and untracked (not ignored) files under ``repo/subdir``, as ``git status --porcelain`` lines."""
    out = subprocess.run(["git", "-C", str(repo), "status", "--porcelain", "--", subdir], capture_output=True, text=True,
                         check=True).stdout
    return out.splitlines()


def code_provenance(repo: Path, subdir: str) -> dict[str, Any]:
    """Which code runs: ``{"commit", "source", "dirty"}`` for the code under ``repo/subdir``.

    In a git work tree (``repo/.git`` exists) the commit is HEAD, ``dirty`` says whether ``subdir`` has uncommitted
    changes, and ``source`` is ``"git"``.  A deployment snapshot (``git archive`` of a commit: no ``.git``, a top-level
    ``VERSION`` file holding exactly that 40-hex commit) is immutable by deployment rule, so its commit is the file's,
    ``dirty`` is False and ``source`` is ``"snapshot"``.  Anything else has no provenance: ``RuntimeError``."""
    if (repo / ".git").exists():
        info = git_info(repo)
        if info["commit"] is None:
            raise RuntimeError(f"{repo} is a git checkout whose HEAD cannot be read")
        return {"commit": info["commit"], "source": "git", "dirty": bool(dirty_files(repo, subdir))}
    version = repo / "VERSION"
    text = version.read_text().strip() if version.is_file() else ""
    if not re.fullmatch(r"[0-9a-f]{40}", text):
        raise RuntimeError(f"{repo} is not a git checkout and {version} is missing or not a 40-hex commit: no provenance")
    return {"commit": text, "source": "snapshot", "dirty": False}


def _cudnn_version() -> int | str:
    """cuDNN runtime version, or the reason it cannot be read (e.g. a mixed cuDNN install)."""
    try:
        return torch.backends.cudnn.version()
    except RuntimeError as exc:
        return f"unreadable: {str(exc).splitlines()[0]}"


def env_info() -> dict[str, Any]:
    """Python / package / CUDA / GPU versions."""
    versions = {}
    for pkg in PACKAGES:
        try:
            versions[pkg] = metadata.version(pkg)
        except metadata.PackageNotFoundError:
            versions[pkg] = None
    cuda = torch.cuda.is_available()
    return {"python": sys.version.split()[0], "platform": platform.platform(), "packages": versions,
            "cuda": torch.version.cuda, "cudnn": _cudnn_version(),
            "gpus": [torch.cuda.get_device_name(i) for i in range(torch.cuda.device_count())] if cuda else []}
