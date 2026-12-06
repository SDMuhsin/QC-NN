"""Command line: ``python -m qbench {train,eval,bench} ...``.

    python -m qbench train [-c FILE.yaml ...] key.sub=value ...    # new run (presets + files + overrides)
    python -m qbench train --resume RUN_DIR                         # continue RUN_DIR from checkpoints/last.pt
    python -m qbench eval RUN_DIR --split val|test [--ckpt best|last]
    python -m qbench bench [-c FILE.yaml ...] key.sub=value ... [--iters 300]
"""
from __future__ import annotations

import argparse
import dataclasses
import json
from pathlib import Path

import torch

from . import config as config_mod
from .config import Config


def _device() -> torch.device:
    if not torch.cuda.is_available():
        raise RuntimeError("qbench needs a CUDA device (select one with CUDA_VISIBLE_DEVICES)")
    return torch.device("cuda", 0)


def _resolve(args: argparse.Namespace) -> Config:
    return config_mod.resolve(args.config, args.overrides)


def _train(args: argparse.Namespace) -> None:
    from .engine.trainer import Trainer

    if args.resume:
        if args.config or args.overrides:
            raise SystemExit("--resume takes the run's own config.yaml; no -c / overrides")
        cfg = config_mod.load(Path(args.resume) / "config.yaml")
        cfg = dataclasses.replace(cfg, run=dataclasses.replace(cfg.run, resume=True))
    else:
        cfg = _resolve(args)
    print(json.dumps(Trainer(cfg, _device()).fit(), indent=2))


def _eval(args: argparse.Namespace) -> None:
    from .engine.run_eval import evaluate_run

    print(json.dumps(evaluate_run(Path(args.run), args.split, args.ckpt, _device()), indent=2))


def _bench(args: argparse.Namespace) -> None:
    from .bench import run_bench

    print(json.dumps(run_bench(_resolve(args), _device(), args.iters, args.warmup), indent=2))


def main(argv: list[str] | None = None) -> None:
    """Entry point."""
    parser = argparse.ArgumentParser(prog="qbench", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="cmd", required=True)

    def add_config_args(p: argparse.ArgumentParser) -> None:
        p.add_argument("-c", "--config", action="append", default=[], help="YAML config file (repeatable)")
        p.add_argument("overrides", nargs="*", help="dotted overrides, e.g. data.name=cifar10 optim.lr=0.05")

    p = sub.add_parser("train", help="train a run")
    add_config_args(p)
    p.add_argument("--resume", default="", help="run directory to continue")
    p.set_defaults(fn=_train)

    p = sub.add_parser("eval", help="evaluate a run's checkpoint")
    p.add_argument("run", help="run directory")
    p.add_argument("--split", choices=["val", "test"], default="val",
                   help="val = held-out validation split; test = official test set (final evaluation only)")
    p.add_argument("--ckpt", choices=["best", "last"], default="best")
    p.set_defaults(fn=_eval)

    p = sub.add_parser("bench", help="measure loader / step / end-to-end training throughput")
    add_config_args(p)
    p.add_argument("--iters", type=int, default=300)
    p.add_argument("--warmup", type=int, default=30)
    p.set_defaults(fn=_bench)

    args = parser.parse_args(argv)
    args.fn(args)
