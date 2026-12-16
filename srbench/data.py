"""SR data: DIV2K train (800 HR images + the official MATLAB-bicubic x4 LR images) held in RAM as uint8, random aligned
patches with flip / rot90 augmentation, and the four test sets (Set5, Set14, B100 = BSD100, Urban100) whose LR images
are made from the HR images by MATLAB-style bicubic (``imresize``).

Layout under ``root`` (default ``/workspace/datasets/sr``): ``DIV2K/HR/*.png``, ``DIV2K/LR_x4/*x4.png``,
``<Set>/HR/**/*.png`` for the test sets.
"""
from __future__ import annotations

import queue
import threading
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import cv2
import numpy as np
import torch

from .imresize import bicubic_lr

ROOT = Path("/workspace/datasets/sr")
TEST_SETS = ("Set5", "Set14", "BSD100", "Urban100")
SCALE = 4


def read_rgb(path: Path) -> np.ndarray:
    img = cv2.imread(str(path), cv2.IMREAD_COLOR)
    if img is None:
        raise FileNotFoundError(path)
    return cv2.cvtColor(img, cv2.COLOR_BGR2RGB)


def modcrop(img: np.ndarray, scale: int = SCALE) -> np.ndarray:
    h, w = img.shape[0] // scale * scale, img.shape[1] // scale * scale
    return img[:h, :w]


def load_div2k(root: Path = ROOT, limit: int | None = None) -> tuple[list[np.ndarray], list[np.ndarray]]:
    hr_files = sorted((root / "DIV2K" / "HR").glob("*.png"))[:limit]
    lr_files = [root / "DIV2K" / "LR_x4" / f"{p.stem}x4.png" for p in hr_files]
    with ThreadPoolExecutor(16) as pool:
        hr = list(pool.map(read_rgb, hr_files))
        lr = list(pool.map(read_rgb, lr_files))
    for h, l in zip(hr, lr):
        if h.shape[0] != l.shape[0] * SCALE or h.shape[1] != l.shape[1] * SCALE:
            raise ValueError(f"HR {h.shape} / LR {l.shape} do not match")
    return hr, lr


def load_test_set(name: str, root: Path = ROOT) -> list[tuple[str, np.ndarray, np.ndarray]]:
    """``[(file stem, LR uint8, HR uint8 modcropped)]``."""
    files = sorted((root / name / "HR").rglob("*.png"))
    if not files:
        raise FileNotFoundError(f"no images under {root / name / 'HR'}")
    out = []
    for p in files:
        hr = modcrop(read_rgb(p))
        out.append((p.stem, bicubic_lr(hr, SCALE), hr))
    return out


def sample_batch(hr: list[np.ndarray], lr: list[np.ndarray], batch: int, patch: int, rng: np.random.Generator,
                 ) -> tuple[np.ndarray, np.ndarray]:
    """``batch`` aligned (LR ``patch`` x ``patch``, HR ``patch * 4``) crops of random images, random flips / rot90."""
    xs, ys = [], []
    for i in rng.integers(0, len(hr), batch):
        h, w = lr[i].shape[:2]
        y, x = int(rng.integers(0, h - patch + 1)), int(rng.integers(0, w - patch + 1))
        a = lr[i][y:y + patch, x:x + patch]
        b = hr[i][y * SCALE:(y + patch) * SCALE, x * SCALE:(x + patch) * SCALE]
        if rng.random() < 0.5:
            a, b = a[:, ::-1], b[:, ::-1]
        if rng.random() < 0.5:
            a, b = a[::-1], b[::-1]
        k = int(rng.integers(0, 4))
        xs.append(np.rot90(a, k)), ys.append(np.rot90(b, k))
    return np.ascontiguousarray(np.stack(xs)), np.ascontiguousarray(np.stack(ys))


class Prefetcher:
    """Background thread producing ``(lr, hr)`` float tensors in [0, 1] on ``device``."""

    def __init__(self, hr: list[np.ndarray], lr: list[np.ndarray], batch: int, patch: int, seed: int,
                 device: torch.device, depth: int = 6) -> None:
        self.args = (hr, lr, batch, patch)
        self.rng = np.random.default_rng(seed)
        self.device = device
        self.q: queue.Queue = queue.Queue(depth)
        threading.Thread(target=self._run, daemon=True).start()

    def _run(self) -> None:
        while True:
            x, y = sample_batch(*self.args, self.rng)
            self.q.put((torch.from_numpy(x).pin_memory(), torch.from_numpy(y).pin_memory()))

    def next(self) -> tuple[torch.Tensor, torch.Tensor]:
        x, y = self.q.get()
        f = lambda t: t.to(self.device, non_blocking=True).permute(0, 3, 1, 2).float().div_(255.0)
        return f(x), f(y)
