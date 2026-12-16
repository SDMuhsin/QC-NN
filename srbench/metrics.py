"""PSNR / SSIM on the Y channel (ITU-R BT.601 as MATLAB ``rgb2ycbcr``), border of ``shave`` pixels removed.

Follows BasicSR's ``calculate_psnr`` / ``calculate_ssim`` with ``test_y_channel=True``: images are uint8 RGB, Y is rounded to
integers, SSIM uses an 11x11 Gaussian window (sigma 1.5) over the valid region, ``C1 = (0.01 * 255)^2``,
``C2 = (0.03 * 255)^2``.
"""
from __future__ import annotations

import cv2
import numpy as np


def rgb_to_y(img: np.ndarray) -> np.ndarray:
    """``[H, W, 3]`` uint8 RGB -> ``[H, W]`` float64 Y in [16, 235], rounded to integers."""
    y = (img.astype(np.float64) / 255.0) @ np.array([65.481, 128.553, 24.966]) + 16.0
    return np.round(y)


def psnr(a: np.ndarray, b: np.ndarray) -> float:
    mse = float(np.mean((a - b) ** 2))
    return float("inf") if mse == 0 else 10.0 * np.log10(255.0 ** 2 / mse)


def ssim(a: np.ndarray, b: np.ndarray) -> float:
    c1, c2 = (0.01 * 255) ** 2, (0.03 * 255) ** 2
    g = cv2.getGaussianKernel(11, 1.5)
    window = g @ g.T
    mu_a = cv2.filter2D(a, -1, window)[5:-5, 5:-5]
    mu_b = cv2.filter2D(b, -1, window)[5:-5, 5:-5]
    var_a = cv2.filter2D(a ** 2, -1, window)[5:-5, 5:-5] - mu_a ** 2
    var_b = cv2.filter2D(b ** 2, -1, window)[5:-5, 5:-5] - mu_b ** 2
    cov = cv2.filter2D(a * b, -1, window)[5:-5, 5:-5] - mu_a * mu_b
    m = ((2 * mu_a * mu_b + c1) * (2 * cov + c2)) / ((mu_a ** 2 + mu_b ** 2 + c1) * (var_a + var_b + c2))
    return float(m.mean())


def y_metrics(sr: np.ndarray, hr: np.ndarray, shave: int = 4) -> tuple[float, float]:
    """(PSNR, SSIM) of two uint8 RGB images on the Y channel with ``shave`` border pixels removed."""
    ya, yb = rgb_to_y(sr), rgb_to_y(hr)
    if shave:
        ya, yb = ya[shave:-shave, shave:-shave], yb[shave:-shave, shave:-shave]
    return psnr(ya, yb), ssim(ya, yb)
