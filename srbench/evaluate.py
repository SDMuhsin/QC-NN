"""Evaluation of PlainUSR-M x4 on the test sets: PSNR / SSIM on Y, shave 4, uint8 outputs; and the bicubic floor.

``python -m srbench.evaluate --out runs/srbench/bicubic`` writes the bicubic results.
"""
from __future__ import annotations

import argparse
import csv
import json
from pathlib import Path

import numpy as np
import torch
from torch import nn

from .data import SCALE, TEST_SETS, load_test_set
from .imresize import imresize
from .metrics import y_metrics

Sets = dict[str, list[tuple[str, np.ndarray, np.ndarray]]]


def load_sets(names: tuple[str, ...] = TEST_SETS) -> Sets:
    return {n: load_test_set(n) for n in names}


def evaluate_images(upscale, sets: Sets) -> dict[str, tuple[float, float]]:
    """Mean (PSNR, SSIM) per set of ``upscale(lr uint8) -> sr uint8``."""
    out = {}
    for name, items in sets.items():
        m = np.array([y_metrics(upscale(lr), hr, SCALE) for _, lr, hr in items])
        out[name] = (float(m[:, 0].mean()), float(m[:, 1].mean()))
    return out


@torch.no_grad()
def upscale(model: nn.Module, lr: np.ndarray, device: torch.device) -> np.ndarray:
    """The x4 uint8 output of ``model`` (in the mode the caller set) for ``lr`` (uint8 RGB)."""
    x = torch.from_numpy(lr).to(device).permute(2, 0, 1)[None].float() / 255.0
    y = model(x).clamp(0, 1)[0].permute(1, 2, 0) * 255.0
    return y.round().byte().cpu().numpy()


@torch.no_grad()
def evaluate(model: nn.Module, sets: Sets, device: torch.device) -> dict[str, tuple[float, float]]:
    was_training = model.training
    model.eval()
    out = evaluate_images(lambda lr: upscale(model, lr, device), sets)
    model.train(was_training)
    return out


def bicubic_upscale(lr: np.ndarray) -> np.ndarray:
    return np.clip(np.round(imresize(lr, SCALE)), 0, 255).astype(np.uint8)


def write_results(path: Path, res: dict[str, tuple[float, float]]) -> None:
    with open(path, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["set", "psnr_y", "ssim_y"])
        for name, (p, s) in res.items():
            w.writerow([name, f"{p:.4f}", f"{s:.5f}"])


def main() -> None:
    p = argparse.ArgumentParser(prog="srbench.evaluate")
    p.add_argument("--out", type=Path, required=True)
    a = p.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    res = evaluate_images(bicubic_upscale, load_sets())
    write_results(a.out / "results.csv", res)
    print(json.dumps(res))


if __name__ == "__main__":
    main()
