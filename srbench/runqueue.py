"""Local run queue of the nine arms on one GPU (cuda:0 only), at most ``--jobs`` processes at a time.

``python -m srbench.runqueue``            main arms into ``runs/srbench/main/<arm>/``: fp (scratch, 120k iterations) first;
                                         the from-fp arms (90k, init from ``main/fp/final.pt``) start once it has
                                         finished; esbnn and cyclebnn (scratch, 120k) run meanwhile;
``python -m srbench.runqueue --seeds 2 3`` the same arms for further seeds into ``runs/srbench/seeds/s<seed>/<arm>/``,
                                         longest arm first; every fine-tuned arm of every seed starts from the one
                                         ``main/fp/final.pt`` (the seed varies the quantized training only), fp / esbnn /
                                         cyclebnn train from scratch per seed;
``python -m srbench.runqueue --smoke``   300 iterations per arm (chunk 100) into ``runs/srbench/smoke_methods/<arm>/``,
                                         no waiting.

An arm whose ``summary.json`` exists is skipped; a failed arm is reported at the end (exit status 1), the others go on.
``run_jobs`` is the scheduler shared with ``srbench.lr_probe``.
"""
from __future__ import annotations

import argparse
import os
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path

from .methods import ARMS, FROM_FP

REPO = Path(__file__).resolve().parent.parent
RUNS = REPO / "runs" / "srbench"
DEVICE = "cuda:0"

# Backbone Adam lr per arm: the best of {5e-4, 1e-4, 2e-5} on Set5 after 2000 iterations (``srbench.lr_probe``).
LR = {
    "fp": 5e-4,
    "qc_a32": 5e-4,
    "qc": 5e-4,
    "ttq": 5e-4,
    "attq": 5e-4,
    "pttq": 5e-4,
    "ema_pttq": 5e-4,
    "esbnn": 5e-4,
    "cyclebnn": 5e-4,
}
# Iterations per arm (sized to fit about 21 h on 3 concurrent processes): fp and the scratch binary arms 120k, the arms
# initialised from fp 90k.
ITERS = {arm: 90_000 if arm in FROM_FP else 120_000 for arm in ARMS}
ORDER = ("fp", "esbnn", "cyclebnn", "qc", "qc_a32", "ttq", "attq", "pttq", "ema_pttq")     # seed 1: fp first, the rest waits for it
# Further seeds (fp is already there): longest (s/it x iterations) first.
SEED_ORDER = ("cyclebnn", "esbnn", "fp", "ema_pttq", "pttq", "ttq", "attq", "qc", "qc_a32")


@dataclass
class Job:
    name: str
    cmd: list[str]
    out: Path                       # the job is done when ``out / "summary.json"`` exists
    after: Path | None = None       # not started before this file exists


def command(arm: str, out: Path, iters: int, lr: float, init: Path | None, extra: tuple[str, ...] = (),
            seed: int = 1) -> list[str]:
    cmd = [sys.executable, "-m", "srbench.method_run", "--method", arm, "--out", str(out), "--device", DEVICE,
           "--iters", str(iters), "--lr", str(lr), "--seed", str(seed), *extra]
    return cmd + ["--init", str(init)] if init else cmd


def run_jobs(jobs: list[Job], max_jobs: int) -> list[str]:
    """Run the jobs not yet done, at most ``max_jobs`` at once, in order; a job waits for its ``after`` file.  Returns
    the names of the failed jobs."""
    pending = [j for j in jobs if not (j.out / "summary.json").exists()]
    running: dict[str, subprocess.Popen] = {}
    failed: list[str] = []
    while pending or running:
        for job in [j for j in pending if j.after is None or j.after.exists()]:
            if len(running) >= max_jobs:
                break
            pending.remove(job)
            job.out.mkdir(parents=True, exist_ok=True)
            running[job.name] = subprocess.Popen(
                job.cmd, cwd=REPO, stdout=open(job.out.parent / f"{job.out.name}.log", "w"), stderr=subprocess.STDOUT,
                stdin=subprocess.DEVNULL, env={**os.environ, "OMP_NUM_THREADS": "4"})
            print(f"started {job.name} pid {running[job.name].pid}", flush=True)
        time.sleep(10)
        for name, proc in list(running.items()):
            if proc.poll() is not None:
                del running[name]
                if proc.returncode:
                    failed.append(name)
                print(f"finished {name} exit {proc.returncode}", flush=True)
    return failed


def build_jobs(root: Path, seeds_root: Path, arms: list[str], seeds: list[int], smoke: bool) -> list[Job]:
    """Jobs of ``arms`` x ``seeds`` (arm-major, so the longest arm of all seeds starts first); seed 1 runs in ``root/<arm>``,
    the others in ``seeds_root/s<seed>/<arm>``.  Fine-tuned arms init from ``root/fp/final.pt`` (seed 1's fp run) and wait for it when it is to be trained by this very queue."""
    fp_init = root / "fp" / "final.pt"
    flags = ("--iters", "300", "--chunk", "100", "--warmup", "20", "--eval-every", "300", "--log-every", "50",
             "--train-images", "100")
    jobs = []
    for arm in arms:
        for seed in seeds:
            if arm in FROM_FP and not fp_init.exists() and not (1 in seeds and "fp" in arms):
                raise FileNotFoundError(f"{arm}: {fp_init} is missing and this queue does not train it")
            out = root / arm if seed == 1 else seeds_root / f"s{seed}" / arm
            cmd = command(arm, out, 300 if smoke else ITERS[arm], LR[arm], fp_init if arm in FROM_FP else None,
                          flags if smoke else (), seed)     # the later --iters / --chunk values override the first ones
            jobs.append(Job(arm if seed == 1 else f"s{seed}/{arm}", cmd, out,
                            after=fp_init if arm in FROM_FP and not fp_init.exists() else None))
    return jobs


def main() -> int:
    p = argparse.ArgumentParser(prog="srbench.runqueue")
    p.add_argument("--smoke", action="store_true")
    p.add_argument("--jobs", type=int, default=3)
    p.add_argument("--seeds", type=int, nargs="+", default=[1])
    p.add_argument("--arms", nargs="*", choices=ARMS, help="default: all nine, in the order of the seeds' queue")
    a = p.parse_args()
    arms = a.arms or list(ORDER if 1 in a.seeds else SEED_ORDER)
    root = RUNS / "smoke_methods" if a.smoke else RUNS / "main"
    seeds_root = root / "seeds" if a.smoke else RUNS / "seeds"
    failed = run_jobs(build_jobs(root, seeds_root, arms, a.seeds, a.smoke), a.jobs)
    print("failed:", failed or "none", flush=True)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
