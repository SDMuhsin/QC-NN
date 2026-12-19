"""One directory per run::

    <out_root>/<dataset>/<model>/<run_name>/
        config.yaml          fully resolved config
        meta.json            git commit + dirty flag, environment, command, split, model / method summary
        resume_<epoch>.json  the same provenance for every resume
        metrics.jsonl        one JSON record per epoch (train + val metrics, lr, method stats, timing)
        summary.json         best / last validation result, updated every epoch
        checkpoints/{best,last}.pt
        eval_<split>_<ckpt>.json   written by ``qbench eval``
        reeval.json          written by ``qbench reeval``: last checkpoint, val + test, with the code of that commit
"""
from __future__ import annotations

import json
import sys
from pathlib import Path
from typing import Any

from .. import config as config_mod
from ..config import REPO_ROOT, Config
from .meta import env_info, git_info


def summary_dict(best: dict[str, Any], last_val: dict[str, float], epoch: int) -> dict[str, Any]:
    """Content of ``summary.json``: the best validation result and the last epoch's."""
    return {"best": best, "last": {"epoch": epoch, **{f"val_{k}": v for k, v in last_val.items()}}}


class RunDir:
    """Paths and writers of one run directory."""

    def __init__(self, path: Path) -> None:
        self.path = path
        self.checkpoints = path / "checkpoints"
        self.config = path / "config.yaml"
        self.metrics = path / "metrics.jsonl"
        self.summary = path / "summary.json"

    @classmethod
    def create(cls, cfg: Config) -> RunDir:
        """Create ``cfg.run_dir`` and write ``config.yaml``; with ``run.resume`` reopen it (config untouched)."""
        run = cls(cfg.run_dir)
        if cfg.run.resume:
            if not (run.checkpoints / "last.pt").exists():
                raise FileNotFoundError(f"run.resume: no checkpoint at {run.checkpoints / 'last.pt'}")
            return run
        if run.path.exists():
            raise FileExistsError(f"{run.path} exists; choose another run.name, or resume it")
        run.checkpoints.mkdir(parents=True)
        config_mod.save(cfg, run.config)
        return run

    def write_meta(self, name: str, extra: dict[str, Any]) -> None:
        """``<name>`` (JSON): provenance (command, git, environment) plus ``extra``."""
        meta = {"command": sys.argv, "git": git_info(REPO_ROOT), "env": env_info(), **extra}
        (self.path / name).write_text(json.dumps(meta, indent=2, default=str))

    def records(self) -> list[dict[str, Any]]:
        """The epoch records (epoch >= 0) of ``metrics.jsonl`` (empty when the run has none yet; a torn last line is
        ignored); the optional epoch -1 record (initial state) is left to direct readers of the file."""
        if not self.metrics.exists():
            return []
        out = []
        for line in self.metrics.read_text().splitlines():
            try:
                record = json.loads(line)
            except json.JSONDecodeError:
                break
            if record["epoch"] >= 0:
                out.append(record)
        return out

    def is_finished(self, epochs: int) -> bool:
        """True when all ``epochs`` epochs have a record."""
        return len(self.records()) >= epochs

    def truncate_metrics(self, epochs: int) -> None:
        """Keep only the records of the first ``epochs`` epochs (records written after the resumed checkpoint)."""
        if self.metrics.exists():
            lines = self.metrics.read_text().splitlines()
            kept = [ln for ln in lines if json.loads(ln)["epoch"] < epochs]
            self.metrics.write_text("".join(ln + "\n" for ln in kept))

    def log_epoch(self, record: dict[str, Any]) -> None:
        """Append one epoch record to ``metrics.jsonl``."""
        with open(self.metrics, "a") as fh:
            fh.write(json.dumps(record) + "\n")

    def write_json(self, name: str, data: dict[str, Any]) -> None:
        """Write ``<name>`` (a JSON file in the run directory)."""
        (self.path / name).write_text(json.dumps(data, indent=2))
