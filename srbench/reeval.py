"""Re-run the final evaluation of a finished run with the current code.

``python -m srbench.reeval runs/srbench/main/ttq``  loads ``final.pt`` into the arm's model as the current code builds it,
evaluates the four test sets like ``srbench.method_run`` does at its end, and rewrites ``results.csv`` and the ``results``
of ``summary.json``.  The previous files are kept as ``results_superseded.csv`` / ``summary_superseded.json`` (a copy;
an earlier superseded copy is never overwritten), and ``summary.json`` gets ``reeval`` = the code version (commit, dirty
flag) of the re-evaluation.  Refused while ``qbench/`` or ``srbench/`` has uncommitted changes, so that only committed
code produces reported numbers.
"""
from __future__ import annotations

import argparse
import json
import shutil
import time
from pathlib import Path

import torch

from .efficiency import build_arm
from .evaluate import load_sets
from .method_run import final_evaluation
from .provenance import code_version


def keep_superseded(run_dir: Path) -> None:
    """Copy ``summary.json`` / ``results.csv`` to their ``_superseded`` names; error if a copy already exists."""
    for name, kept in (("summary.json", "summary_superseded.json"), ("results.csv", "results_superseded.csv")):
        if (run_dir / kept).exists():
            raise FileExistsError(f"{run_dir / kept} exists: this run was already re-evaluated")
        shutil.copy2(run_dir / name, run_dir / kept)


def reeval(run_dir: Path, device: str = "cuda:0") -> dict:
    version = code_version()
    if version["dirty"]:
        raise RuntimeError(f"refusing to re-evaluate: uncommitted changes in {version['dirty_files']}")
    summary = json.loads((run_dir / "summary.json").read_text())
    state = torch.load(run_dir / "final.pt", map_location="cpu")
    dev = torch.device(device)
    model = build_arm(summary["method"], state).to(dev)
    keep_superseded(run_dir)
    summary["results"] = final_evaluation(model, load_sets(), dev, run_dir)
    summary["reeval"] = {**version, "time": time.strftime("%Y-%m-%d %H:%M:%S UTC", time.gmtime())}
    (run_dir / "summary.json").write_text(json.dumps(summary, indent=1, default=float))
    return summary


def main() -> None:
    p = argparse.ArgumentParser(prog="srbench.reeval")
    p.add_argument("run_dir", type=Path)
    p.add_argument("--device", default="cuda:0")
    a = p.parse_args()
    print(json.dumps(reeval(a.run_dir, a.device)["results"]))


if __name__ == "__main__":
    main()
