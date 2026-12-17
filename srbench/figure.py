"""Qualitative-comparison figures: for chosen test images, the HR image with the crop box and, for the crop, HR, bicubic and
the x4 output of every arm, each labelled with the arm and that image's Y-PSNR / Y-SSIM.

``python -m srbench.figure RUNS_ROOT --images Urban100:img_004 Set14:barbara --out DIR [--auto-crop | --crop X Y W H ...]``

The arms' ``final.pt`` come from the seed-1 runs under ROOT (discovered as ``srbench.report`` does, arm and seed from
``summary.json``); an arm without a finished run is skipped with a printed warning.  Every output is made for the whole
test image and the labelled numbers are its whole-image Y-PSNR / Y-SSIM (``srbench.evaluate``, as in the tables).
``--crop`` takes one ``X Y W H`` (HR pixels) per image, in the order of ``--images``.  ``--auto-crop`` takes, per image, the
``--patch``-sized window (stride ``--stride``, HR pixels, row-major scan, first maximum wins) with the largest absolute
Y-PSNR difference between the ``fp`` and ``qc`` outputs, and prints the choice.  Writes ``<set>_<name>.{pdf,png}``.
"""
from __future__ import annotations

import argparse
import math
from dataclasses import dataclass
from pathlib import Path

import numpy as np
import torch

from .data import SCALE
from .efficiency import build_arm
from .evaluate import bicubic_upscale, evaluate, load_sets
from .methods import ARMS
from .metrics import psnr, rgb_to_y, y_metrics
from .report import find_runs

SEED = 1
COMPARE = ("fp", "qc")                       # the arms whose PSNR spread selects an automatic crop
COLS = 4
PSNR_CAP = 100.0                             # dB, for windows that are exactly equal

Crop = tuple[int, int, int, int]             # x, y, w, h in HR pixels


@dataclass(frozen=True)
class Panel:
    label: str
    image: np.ndarray                        # uint8 RGB, the crop
    psnr: float | None = None                # None: the HR reference


def parse_image(spec: str) -> tuple[str, str]:
    name, sep, stem = spec.partition(":")
    if not sep or not stem:
        raise ValueError(f"--images entries are <set>:<name>, got {spec!r}")
    return name, stem


def arm_models(roots: list[Path], device: torch.device, seed: int = SEED) -> dict[str, torch.nn.Module]:
    """Trained model of every arm that has a finished ``seed`` run with ``final.pt``; the others are warned about."""
    pending: list[Path] = []
    runs = {r.arm: r for r in find_runs(roots, allow_unfinished=True, pending=pending) if r.seed == seed}
    models = {}
    for arm in ARMS:
        run = runs.get(arm)
        if run is None or not (run.dir / "final.pt").exists():
            print(f"WARNING skipping {arm}: no finished seed-{seed} run with final.pt under {[str(r) for r in roots]}")
            continue
        models[arm] = build_arm(arm, torch.load(run.dir / "final.pt", map_location="cpu")).to(device)
    return models


@torch.no_grad()
def upscale(model: torch.nn.Module, lr: np.ndarray, device: torch.device) -> np.ndarray:
    """The x4 uint8 output of ``model`` for ``lr``, as ``srbench.evaluate.evaluate`` produces it."""
    x = torch.from_numpy(lr).to(device).permute(2, 0, 1)[None].float() / 255.0
    return (model.eval()(x).clamp(0, 1)[0].permute(1, 2, 0) * 255.0).round().byte().cpu().numpy()


def image_metrics(model: torch.nn.Module, item: tuple, device: torch.device) -> tuple[float, float]:
    """(Y-PSNR, Y-SSIM) of one image through ``srbench.evaluate.evaluate`` (a set of one image)."""
    return evaluate(model, {"img": [item]}, device)["img"]


def patch_psnrs(sr: np.ndarray, hr: np.ndarray, patch: int, stride: int) -> np.ndarray:
    """Y-PSNR of every window of the scan (rows x cols, row-major) of ``sr`` against ``hr``."""
    ys, yh = rgb_to_y(sr), rgb_to_y(hr)
    h, w = yh.shape
    return np.minimum(PSNR_CAP, np.array([[psnr(ys[y:y + patch, x:x + patch], yh[y:y + patch, x:x + patch])
                      for x in range(0, w - patch + 1, stride)] for y in range(0, h - patch + 1, stride)]))


def spread_crop(sr_a: np.ndarray, sr_b: np.ndarray, hr: np.ndarray, patch: int, stride: int) -> Crop:
    """The window with the largest ``|PSNR(sr_a) - PSNR(sr_b)|`` against ``hr`` (capped at ``PSNR_CAP``); first maximum."""
    h, w = hr.shape[:2]
    if patch > min(h, w) or patch % SCALE or stride % SCALE:
        raise ValueError(f"patch {patch} / stride {stride} must be multiples of {SCALE} and fit the {w}x{h} image")
    spread = np.abs(patch_psnrs(sr_a, hr, patch, stride) - patch_psnrs(sr_b, hr, patch, stride))
    row, col = np.unravel_index(int(np.argmax(spread)), spread.shape)
    return int(col) * stride, int(row) * stride, patch, patch


def crop_image(img: np.ndarray, crop: Crop) -> np.ndarray:
    x, y, w, h = crop
    if x < 0 or y < 0 or w <= 0 or h <= 0 or x + w > img.shape[1] or y + h > img.shape[0]:
        raise ValueError(f"crop {crop} outside the {img.shape[1]}x{img.shape[0]} image")
    return img[y:y + h, x:x + w]


def build_panels(hr: np.ndarray, outputs: dict[str, tuple[np.ndarray, tuple[float, float]]], crop: Crop) -> list[Panel]:
    """HR, then every output (``label -> (full image, (psnr, ssim))``) in the given order, cropped, labelled."""
    panels = [Panel("HR", crop_image(hr, crop))]
    panels += [Panel(f"{label}\n{p:.2f} dB / {s:.4f}", crop_image(img, crop), p) for label, (img, (p, s)) in outputs.items()]
    return panels


def draw(title: str, hr: np.ndarray, crop: Crop, panels: list[Panel]):
    """Figure: the HR thumbnail with the crop box, then the panels, ``COLS`` per row."""
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    from matplotlib.patches import Rectangle

    n = len(panels) + 1
    rows = math.ceil(n / COLS)
    fig, axes = plt.subplots(rows, COLS, figsize=(3.0 * COLS, 3.3 * rows), squeeze=False)
    flat = list(axes.ravel())
    for ax in flat[n:]:
        ax.remove()
    flat[0].imshow(hr)
    flat[0].add_patch(Rectangle((crop[0] - 0.5, crop[1] - 0.5), crop[2], crop[3], fill=False, edgecolor="red", lw=1.5))
    flat[0].set_title(f"{title}  crop x={crop[0]} y={crop[1]} {crop[2]}x{crop[3]}", fontsize=7)
    for ax, p in zip(flat[1:n], panels):
        ax.imshow(p.image, interpolation="nearest")
        ax.set_title(p.label, fontsize=8)
    for ax in flat[:n]:
        ax.set_xticks([])
        ax.set_yticks([])
    fig.tight_layout()
    return fig


def make_figure(set_name: str, stem: str, item: tuple, models: dict[str, torch.nn.Module], device: torch.device,
                crop: Crop | None, patch: int, stride: int):
    """(figure, crop) for one test image; ``crop`` None picks the fp-vs-qc spread crop (needs both arms)."""
    _, lr, hr = item
    bic = bicubic_upscale(lr)
    outputs = {"bicubic": (bic, y_metrics(bic, hr, SCALE))}
    sr = {}
    for arm, model in models.items():
        sr[arm] = upscale(model, lr, device)
        outputs[arm] = (sr[arm], image_metrics(model, item, device))
    if crop is None:
        if not all(a in sr for a in COMPARE):
            raise RuntimeError(f"--auto-crop needs the arms {COMPARE}; missing {[a for a in COMPARE if a not in sr]}")
        crop = spread_crop(sr[COMPARE[0]], sr[COMPARE[1]], hr, patch, stride)
        print(f"{set_name}:{stem}: auto-crop x={crop[0]} y={crop[1]} w={crop[2]} h={crop[3]} "
              f"(largest |Y-PSNR {COMPARE[0]} - {COMPARE[1]}| over {patch}px windows, stride {stride})")
    return draw(f"{set_name}:{stem}", hr, crop, build_panels(hr, outputs, crop)), crop


def main() -> int:
    p = argparse.ArgumentParser(prog="srbench.figure")
    p.add_argument("roots", type=Path, nargs="+")
    p.add_argument("--images", nargs="+", required=True, help="<set>:<name>, e.g. Urban100:img_004")
    p.add_argument("--out", type=Path, required=True)
    group = p.add_mutually_exclusive_group(required=True)
    group.add_argument("--crop", nargs=4, type=int, action="append", metavar=("X", "Y", "W", "H"),
                       help="one per image, in order (HR pixels)")
    group.add_argument("--auto-crop", action="store_true")
    p.add_argument("--patch", type=int, default=64, help="auto-crop window (HR pixels)")
    p.add_argument("--stride", type=int, default=16)
    p.add_argument("--device", default="cuda:0" if torch.cuda.is_available() else "cpu")
    a = p.parse_args()
    specs = [parse_image(s) for s in a.images]
    if a.crop is not None and len(a.crop) != len(specs):
        p.error(f"--crop needs one X Y W H per image ({len(specs)}), got {len(a.crop)}")
    crops = [None] * len(specs) if a.auto_crop else [tuple(c) for c in a.crop]
    device = torch.device(a.device)
    models = arm_models(a.roots, device)
    sets = load_sets(tuple(dict.fromkeys(s for s, _ in specs)))
    a.out.mkdir(parents=True, exist_ok=True)
    for (set_name, stem), crop in zip(specs, crops):
        items = {n: (n, lr, hr) for n, lr, hr in sets[set_name]}
        if stem not in items:
            raise SystemExit(f"{set_name} has no image {stem!r}; available: {sorted(items)}")
        fig, crop = make_figure(set_name, stem, items[stem], models, device, crop, a.patch, a.stride)
        for ext in ("pdf", "png"):
            fig.savefig(a.out / f"{set_name}_{stem}.{ext}", dpi=200 if ext == "png" else None)
        print(f"wrote {a.out / f'{set_name}_{stem}'}.pdf/.png")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
