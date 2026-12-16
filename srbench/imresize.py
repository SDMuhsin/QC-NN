"""MATLAB-style bicubic ``imresize`` (cubic kernel a = -0.5, antialiasing when shrinking, mirrored borders).

The algorithm of MATLAB's ``imresize(img, scale, 'bicubic')`` as implemented in BasicSR
(``basicsr/utils/matlab_functions.py``, Apache-2.0, https://github.com/XPixelGroup/BasicSR), which the SR test sets'
LR images and the DIV2K bicubic track follow; re-implemented here with one dense resampling matrix per axis.
"""
from __future__ import annotations

import numpy as np


def _cubic(x: np.ndarray) -> np.ndarray:
    ax = np.abs(x)
    ax2, ax3 = ax ** 2, ax ** 3
    return (1.5 * ax3 - 2.5 * ax2 + 1) * (ax <= 1) + (-0.5 * ax3 + 2.5 * ax2 - 4 * ax + 2) * ((ax > 1) & (ax <= 2))


def _resample_matrix(in_len: int, out_len: int, scale: float) -> np.ndarray:
    """``[out_len, in_len]`` weights of the 1-D bicubic resampling by ``scale`` (kernel widened by 1/scale if < 1)."""
    x = np.arange(1, out_len + 1, dtype=np.float64)
    u = x / scale + 0.5 * (1 - 1 / scale)                      # input position of each output sample (1-based)
    width = 4.0 / scale if scale < 1 else 4.0
    left = np.floor(u - width / 2)
    idx = left[:, None] + np.arange(int(np.ceil(width)) + 2)[None, :]
    dist = u[:, None] - idx
    w = _cubic(dist * scale) * scale if scale < 1 else _cubic(dist)
    w /= w.sum(1, keepdims=True)
    period = 2 * in_len                                        # mirror (symmetric) indices
    m = np.mod(idx.astype(np.int64) - 1, period)
    m = np.where(m >= in_len, period - 1 - m, m)
    mat = np.zeros((out_len, in_len))
    np.add.at(mat, (np.repeat(np.arange(out_len), idx.shape[1]), m.ravel()), w.ravel())
    return mat


def imresize(img: np.ndarray, scale: float) -> np.ndarray:
    """Resize an ``[H, W]`` or ``[H, W, C]`` array by ``scale`` (float64 result, not rounded or clipped)."""
    h, w = img.shape[:2]
    out_h, out_w = int(np.ceil(h * scale)), int(np.ceil(w * scale))
    wh, ww = _resample_matrix(h, out_h, scale), _resample_matrix(w, out_w, scale)
    x = img.astype(np.float64)
    if x.ndim == 2:
        return wh @ x @ ww.T
    return np.einsum("oh,hwc,pw->opc", wh, x, ww, optimize=True)


def bicubic_lr(hr: np.ndarray, scale: int) -> np.ndarray:
    """uint8 LR image of an HR uint8 image (HR size a multiple of ``scale``): MATLAB bicubic down, round, clip."""
    return np.clip(np.round(imresize(hr, 1 / scale)), 0, 255).astype(np.uint8)
