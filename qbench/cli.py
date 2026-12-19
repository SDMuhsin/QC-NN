"""Command line: ``python -m qbench {train,eval,reeval,pretrained,bench,grid,report,search,final} ...``.

    python -m qbench train [-c FILE.yaml ...] key.sub=value ...    # new run (presets + files + overrides)
    python -m qbench pretrained [-c FILE.yaml ...] key.sub=value ...   # torchvision weights as an FP run (ImageNet resnet18)
    python -m qbench train --resume RUN_DIR                         # continue RUN_DIR from checkpoints/last.pt
    python -m qbench eval RUN_DIR --split val|test [--ckpt best|last]
    python -m qbench reeval RUN_DIR                  # last.pt on val + test with the current (clean) code -> RUN_DIR/reeval.json
    python -m qbench bench [-c FILE.yaml ...] key.sub=value ... [--iters 300]
    python -m qbench grid SPEC.yaml [--dry-run]      # run (or continue) every run of a grid, scheduled over the GPUs
    python -m qbench report SPEC.yaml                # summary table + anomaly checks of a grid
    python -m qbench search gen SPEC.yaml OUT_DIR    # random search: trials.csv + one hardcoded sbatch script per job
    python -m qbench search collect SPEC.yaml OUT.csv   # its results (read-only), one row per trial
    python -m qbench final collect ROOT OUT.csv      # final runs ROOT/<dataset>/<model>/<method>/s<seed>: one row per run
    python -m qbench final stats IN.csv OUT.md       # pre-registered paired analysis of that CSV
"""
from __future__ import annotations

import argparse
import dataclasses
import json
import os
import signal
import sys
from pathlib import Path

import torch

from . import config as config_mod
from .config import Config


def _device() -> torch.device:
    if not torch.cuda.is_available():
        raise RuntimeError("qbench needs a CUDA device (select one with CUDA_VISIBLE_DEVICES)")
    return torch.device("cuda", 0)


def _exit_on_sigterm() -> None:
    """Turn SIGTERM into ``SystemExit`` so the process exits through the interpreter and takes its DataLoader workers
    with it.  Under the default action the process dies at once; its workers notice, but a worker whose result pipe
    is full then blocks for ever joining its queue's feeder thread (the loader never set its done event), an orphan."""
    signal.signal(signal.SIGTERM, lambda signum, frame: sys.exit(128 + signum))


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


def _reeval(args: argparse.Namespace) -> None:
    from .engine.reeval import reeval_run

    print(json.dumps(reeval_run(Path(args.run), _device()), indent=2))


def _pretrained(args: argparse.Namespace) -> None:
    from .engine.pretrained import torchvision_state, write_pretrained_run

    cfg = _resolve(args)
    print(json.dumps(write_pretrained_run(cfg, _device(), torchvision_state(cfg.model.name)), indent=2))


def _bench(args: argparse.Namespace) -> None:
    from .bench import run_bench

    print(json.dumps(run_bench(_resolve(args), _device(), args.iters, args.warmup), indent=2))


def _grid(args: argparse.Namespace) -> None:
    from .grid import expand, load_spec
    from .grid.scheduler import Scheduler, check_not_running

    spec = load_spec(args.spec)
    jobs = expand(spec)
    if args.dry_run:
        for job in jobs:
            print(f"{job.key:50s} {job.cost:8s} needs {job.needs or '-'}")
        return
    check_not_running(spec.pid_path)
    spec.root.mkdir(parents=True, exist_ok=True)
    spec.pid_path.write_text(str(os.getpid()))
    scheduler = Scheduler(spec, jobs)
    signal.signal(signal.SIGTERM, lambda *_: scheduler.terminate())
    try:
        status = scheduler.run()
    finally:
        spec.pid_path.unlink(missing_ok=True)
    print(json.dumps({s: sum(v == s for v in status.values()) for s in sorted(set(status.values()))}))


def _report(args: argparse.Namespace) -> None:
    from .grid import expand, load_spec
    from .report import check, collect, write_report

    spec = load_spec(args.spec)
    runs = collect(spec, expand(spec))
    anomalies = check(runs)
    md, _ = write_report(spec, runs, anomalies)
    print(f"{len(runs)} runs, {sum(r.epochs_done >= r.epochs for r in runs)} finished, {len(anomalies)} anomalies -> {md}")
    for a in anomalies:
        print(f"  {a.run}: {a.rule}: {a.detail}")


def _search(args: argparse.Namespace) -> None:
    from .search import collect, generate, load_spec

    spec = load_spec(args.spec)
    if args.action == "gen":
        print(f"{generate(spec, args.out)} job scripts + trials.csv -> {args.out}")
    else:
        rows = collect(spec, args.out)
        print(f"{len(rows)} trials, {sum(r['status'] == 'done' for r in rows)} done -> {args.out}")


def _final(args: argparse.Namespace) -> None:
    from .report import final_runs, paired_stats

    if args.action == "collect":
        rows = final_runs.collect(Path(args.src), args.dataset, args.model, args.methods, args.seeds, Path(args.out))
        print(f"{len(rows)} runs -> {args.out}")
    else:
        Path(args.out).write_text(paired_stats.render(final_runs.read_csv(Path(args.src))))
        print(f"-> {args.out}")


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

    p = sub.add_parser("reeval", help="re-evaluate a run's last checkpoint on val and test with the current code")
    p.add_argument("run", help="run directory")
    p.set_defaults(fn=_reeval)

    p = sub.add_parser("pretrained", help="run directory for torchvision's pretrained weights (FP row, init, teacher)")
    add_config_args(p)
    p.set_defaults(fn=_pretrained)

    p = sub.add_parser("bench", help="measure loader / step / end-to-end training throughput")
    add_config_args(p)
    p.add_argument("--iters", type=int, default=300)
    p.add_argument("--warmup", type=int, default=30)
    p.set_defaults(fn=_bench)

    p = sub.add_parser("grid", help="run every run of a grid spec over the GPUs (skips finished runs, resumes the rest)")
    p.add_argument("spec", help="grid spec YAML (configs/grid/*.yaml)")
    p.add_argument("--dry-run", action="store_true", help="print the expanded jobs and exit")
    p.set_defaults(fn=_grid)

    p = sub.add_parser("report", help="summary table and anomaly checks of a grid")
    p.add_argument("spec", help="grid spec YAML")
    p.set_defaults(fn=_report)

    p = sub.add_parser("search", help="random search: generate the sbatch scripts of a spec, or collect its results")
    p.add_argument("action", choices=["gen", "collect"], help="gen: write trials.csv + job scripts into OUT (a directory); "
                   "collect: read the run directories (read-only) into OUT (a CSV file)")
    p.add_argument("spec", help="search spec YAML (configs/search/*.yaml)")
    p.add_argument("out")
    p.set_defaults(fn=_search)

    p = sub.add_parser("final", help="final runs: collect them into a CSV, or run the paired analysis of that CSV")
    p.add_argument("action", choices=["collect", "stats"])
    p.add_argument("src", help="collect: the final out_root; stats: the collected CSV")
    p.add_argument("out", help="collect: the CSV to write; stats: the Markdown file to write")
    p.add_argument("--dataset", default="cifar10")
    p.add_argument("--model", default="resnet18")
    p.add_argument("--methods", nargs="+", default=["fp", "ttq", "attq", "pttq", "ema_pttq", "qc", "qc_a32", "cyclebnn", "esbnn"])
    p.add_argument("--seeds", nargs="+", type=int, default=list(range(100, 110)))
    p.set_defaults(fn=_final)

    args = parser.parse_args(argv)
    _exit_on_sigterm()  # the grid scheduler installs its own handler (stop launching, forward SIGTERM to its jobs)
    args.fn(args)
