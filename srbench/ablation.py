"""Body ablation: how much of each trained model's Set5 quality comes from its body.

``python -m srbench.ablation ROOT [ROOT ...] --out DIR [--device cuda:0] [--allow-unfinished]``

Runs are found like ``srbench.report`` does (a ROOT is a run directory or a directory of them; arm and seed from
``summary.json``).  Each run's ``final.pt`` is loaded into the arm's model (``srbench.efficiency.build_arm``) and
evaluated on Set5 twice: unchanged, and with the body output set to zero.  The output of the last body block is the only
body output that reaches the tail, so zeroing it removes the body; the head's pass-through channels (the image) remain.
The mean attention-gate value (``sigmoid`` of the block's first input channel) of every block is recorded during the
unchanged pass.  The unchanged Set5 Y-PSNR must equal the one in the run's ``results.csv`` within ``TOLERANCE`` dB,
otherwise the tool stops with an error (the model was not rebuilt faithfully).

Writes ``ablation.csv`` (one row per run), ``ablation_summary.csv`` and ``ablation.md`` (per arm: mean ± sd, ddof=1, and n, of the body-zeroed
PSNR and of its change against the unchanged model, in ``report.ARMS`` order).
"""
from __future__ import annotations

import argparse
import contextlib
import csv
from collections.abc import Callable, Iterator
from dataclasses import dataclass
from pathlib import Path

import numpy as np
import torch
from torch import nn

from .efficiency import build_arm
from .evaluate import evaluate, load_sets
from .methods import ARMS
from .model import BLOCKS
from .report import Run, cell, find_runs, mean_sd, write_csv

SET = "Set5"
LAST_BLOCK = BLOCKS[-1]
TOLERANCE = 0.001                                               # dB, unchanged model vs results.csv


class PsnrMismatch(RuntimeError):
    """The recomputed Set5 PSNR of a run differs from its ``results.csv``."""


@dataclass(frozen=True)
class AblationRow:
    arm: str
    seed: int
    full: float
    zeroed: float
    gates: dict[str, float]

    @property
    def delta(self) -> float:
        return self.zeroed - self.full


@contextlib.contextmanager
def body_zeroed(model: nn.Module) -> Iterator[None]:
    """Within the context the output of the last body block is zero, i.e. the body contributes nothing to the tail."""
    block = getattr(model, LAST_BLOCK)
    forward = block.forward
    block.forward = lambda x: torch.zeros_like(forward(x))
    try:
        yield
    finally:
        del block.forward


def _attention(model: nn.Module, name: str) -> nn.Module:
    return getattr(model, name).body[3]


@contextlib.contextmanager
def gate_recorder(model: nn.Module) -> Iterator[dict[str, list[float]]]:
    """Records, per block, the mean gate value of every forward call (one per test image)."""
    seen: dict[str, list[float]] = {name: [] for name in BLOCKS}
    handles = [_attention(model, name).register_forward_pre_hook(
        lambda _, inp, name=name: seen[name].append(torch.sigmoid(inp[0][:, :1]).mean().item())) for name in BLOCKS]
    try:
        yield seen
    finally:
        for h in handles:
            h.remove()


def measure(model: nn.Module, sets, device: torch.device,
            evaluate_fn: Callable = evaluate) -> tuple[float, float, dict[str, float]]:
    """(Set5 Y-PSNR, Set5 Y-PSNR with the body zeroed, mean gate per block) of ``model``."""
    with gate_recorder(model) as seen:
        full = evaluate_fn(model, sets, device)[SET][0]
    with body_zeroed(model):
        zeroed = evaluate_fn(model, sets, device)[SET][0]
    return full, zeroed, {name: float(np.mean(v)) for name, v in seen.items()}


def results_csv_psnr(run_dir: Path) -> float:
    """The Set5 Y-PSNR in ``run_dir/results.csv``."""
    with open(run_dir / "results.csv") as f:
        for row in csv.DictReader(f):
            if row["set"] == SET:
                return float(row["psnr_y"])
    raise KeyError(f"{run_dir / 'results.csv'}: no {SET} row")


def load_model(run: Run) -> nn.Module:
    """The run's trained model in eval mode (the structure the arm's code builds, with ``final.pt`` loaded)."""
    return build_arm(run.arm, torch.load(run.dir / "final.pt", map_location="cpu")).eval()


def ablate_run(run: Run, sets, device: torch.device, evaluate_fn: Callable = evaluate) -> AblationRow:
    full, zeroed, gates = measure(load_model(run).to(device), sets, device, evaluate_fn)
    recorded = results_csv_psnr(run.dir)
    if abs(full - recorded) > TOLERANCE:
        raise PsnrMismatch(f"{run.dir}: recomputed {SET} PSNR {full:.4f} != results.csv {recorded:.4f} (> {TOLERANCE} dB)")
    return AblationRow(run.arm, run.seed, full, zeroed, gates)


@dataclass
class ArmSummary:
    arm: str
    n: int
    zeroed: tuple[float, float]             # (mean, sd) over seeds; nan when n is 0 (sd: n < 2)
    delta: tuple[float, float]


def aggregate(rows: list[AblationRow], arms: tuple[str, ...] = ARMS) -> list[ArmSummary]:
    """One summary per arm, in ``arms`` order (n = 0 and nan if the arm has no row)."""
    out = []
    for arm in arms:
        mine = [r for r in rows if r.arm == arm]
        out.append(ArmSummary(arm, len(mine), mean_sd([r.zeroed for r in mine]), mean_sd([r.delta for r in mine])))
    return out


def to_markdown(rows: list[AblationRow], pending: list[Path] = ()) -> str:
    out = (f"**Body ablation**, {SET} Y-PSNR (dB), mean ± sd over seeds (n seeds)\n\n"
           "| arm | n | body zeroed | change vs full |\n|---|---|---|---|\n")
    for s in aggregate(rows):
        out += f"| {s.arm} | {s.n} | {cell(*s.zeroed, 2, s.n)} | {cell(*s.delta, 2, s.n)} |\n"
    return out + "".join(f"\npending (no summary.json): {d}" for d in pending) + ("\n" if pending else "")


def to_csv_rows(rows: list[AblationRow]) -> list[list]:
    return [["arm", "seed", "full", "body_zeroed", "delta"] + [f"gate_{b}" for b in BLOCKS]] + [
        [r.arm, r.seed, r.full, r.zeroed, r.delta] + [r.gates[b] for b in BLOCKS] for r in rows]


def summary_csv_rows(rows: list[AblationRow]) -> list[list]:
    return [["arm", "n", "zeroed_mean", "zeroed_sd", "delta_mean", "delta_sd"]] + [
        [s.arm, s.n, *s.zeroed, *s.delta] for s in aggregate(rows)]


def run_ablation(roots: list[Path], out: Path, device: str = "cuda:0", allow_unfinished: bool = False) -> str:
    """Ablate every run under ``roots``, write ``ablation.{csv,md}`` under ``out`` and return the markdown."""
    pending: list[Path] = []
    runs = find_runs(roots, allow_unfinished, pending)
    dev, sets = torch.device(device), load_sets((SET,))
    rows = []
    for run in runs:
        rows.append(ablate_run(run, sets, dev))
        print(f"{run.arm} seed {run.seed}: full {rows[-1].full:.4f} zeroed {rows[-1].zeroed:.4f}", flush=True)
    out.mkdir(parents=True, exist_ok=True)
    write_csv(out / "ablation.csv", to_csv_rows(rows))
    write_csv(out / "ablation_summary.csv", summary_csv_rows(rows))
    text = to_markdown(rows, pending)
    (out / "ablation.md").write_text(text)
    return text


def main() -> int:
    p = argparse.ArgumentParser(prog="srbench.ablation")
    p.add_argument("roots", type=Path, nargs="+")
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--device", default="cuda:0")
    p.add_argument("--allow-unfinished", action="store_true")
    a = p.parse_args()
    print(run_ablation(a.roots, a.out, a.device, a.allow_unfinished))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
