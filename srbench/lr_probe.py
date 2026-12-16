"""Learning-rate probe: every arm at backbone Adam lr in {5e-4, 1e-4, 2e-5}, 2000 iterations (cosine over the 2000,
init as in the main run: ``runs/srbench/fp/final.pt`` for the from-fp arms, scratch otherwise), then Set5 Y-PSNR.

``python -m srbench.lr_probe --jobs 2``  -> ``runs/srbench/lr_probe/results.csv`` (arm, lr, set5_psnr, diverged, s_per_it)
and the per-arm pick (best Set5, ties to the larger lr) on stdout.  A run that died (non-finite loss) is ``diverged``.
s/it is the median of the run's log lines, measured with the other probe / training processes sharing the GPU.
"""
from __future__ import annotations

import argparse
import csv
import json
import re
import statistics
from pathlib import Path

from .methods import ARMS, FROM_FP
from .runqueue import RUNS, Job, command, run_jobs

LRS = (5e-4, 1e-4, 2e-5)
ITERS = 2000
ROOT = RUNS / "lr_probe"
FP_INIT = RUNS / "fp" / "final.pt"


def run_dir(arm: str, lr: float) -> Path:
    return ROOT / f"{arm}_{lr:g}"


def s_per_it(log: Path) -> float:
    vals = [float(v) for v in re.findall(r"([\d.]+) s/it", log.read_text())] if log.exists() else []
    return statistics.median(vals) if vals else float("nan")


def collect() -> list[dict]:
    rows = []
    for arm in ARMS:
        for lr in LRS:
            d = run_dir(arm, lr)
            summary = d / "summary.json"
            psnr = json.loads(summary.read_text())["results"]["Set5"]["psnr_y"] if summary.exists() else float("nan")
            rows.append({"arm": arm, "lr": lr, "set5_psnr": f"{psnr:.4f}", "diverged": int(not psnr == psnr),
                         "s_per_it": f"{s_per_it(d.parent / f'{d.name}.log'):.4f}"})
    return rows


def picks(rows: list[dict]) -> dict[str, float]:
    best = {}
    for arm in ARMS:
        ok = [(float(r["set5_psnr"]), r["lr"]) for r in rows if r["arm"] == arm and not r["diverged"]]
        best[arm] = max(ok)[1] if ok else float("nan")          # max over (psnr, lr): ties go to the larger lr
    return best


def main() -> None:
    p = argparse.ArgumentParser(prog="srbench.lr_probe")
    p.add_argument("--jobs", type=int, default=2)
    a = p.parse_args()
    ROOT.mkdir(parents=True, exist_ok=True)
    jobs = [Job(f"{arm}_{lr:g}", command(arm, run_dir(arm, lr), ITERS, lr, FP_INIT if arm in FROM_FP else None,
                                         ("--chunk", "1000", "--eval-every", str(ITERS), "--final-sets", "Set5")),
                run_dir(arm, lr)) for lr in LRS for arm in ARMS]
    failed = run_jobs(jobs, a.jobs)
    rows = collect()
    with open(ROOT / "results.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=["arm", "lr", "set5_psnr", "diverged", "s_per_it"])
        w.writeheader()
        w.writerows(rows)
    print("failed:", failed or "none")
    print("picked:", picks(rows))


if __name__ == "__main__":
    main()
