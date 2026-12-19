"""Re-evaluate a finished run's last checkpoint with the current code (``python -m qbench reeval RUN_DIR``).

The numbers go to ``reeval.json`` in the run directory; the run's own records (``metrics.jsonl``, ``summary.json``,
``eval_<split>_<ckpt>.json``) are left as they are.  Running it twice rewrites the same file with the same numbers.
"""
from __future__ import annotations

import hashlib
from pathlib import Path
from typing import Any

import torch

from ..config import REPO_ROOT
from ..results.meta import dirty_files, git_info
from ..results.rundir import RunDir
from .run_eval import evaluate_checkpoint

FILE = "reeval.json"
CKPT = "last"
METRICS = ("acc1", "acc5", "loss")


def file_sha256(path: Path) -> str:
    """Hex SHA-256 of a file's bytes."""
    digest = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def reeval_run(run_dir: Path, device: torch.device, require_clean: bool = True) -> dict[str, Any]:
    """Evaluate ``checkpoints/last.pt`` of ``run_dir`` on the validation split and the test set exactly as ``qbench eval``
    does, and write ``reeval.json`` (the code's commit, the checkpoint's epoch and stage, both splits' metrics).  With
    ``require_clean`` a ``qbench/`` tree with uncommitted changes is refused, so the recorded commit is the code that ran."""
    dirty = dirty_files(REPO_ROOT, "qbench")
    if require_clean and dirty:
        raise RuntimeError(f"qbench/ has uncommitted changes, so the commit would not identify the code: {dirty[:5]}")
    run = RunDir(run_dir)
    sha256 = file_sha256(run.checkpoints / f"{CKPT}.pt")
    val, test = (evaluate_checkpoint(run, split, CKPT, device) for split in ("val", "test"))
    result = {"git": git_info(REPO_ROOT), "qbench_dirty": bool(dirty), "checkpoint": CKPT, "sha256": sha256,
              "epoch": test["epoch"], "stage": test["stage"], "val": {k: val[k] for k in METRICS}, "test": {k: test[k] for k in METRICS}}
    run.write_json(FILE, result)
    return result
