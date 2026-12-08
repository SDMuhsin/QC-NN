"""Conv accumulator: acc[o] = exact sum of +/- fx(a) over the nonzero ternary weights, as the array computes it.

Weights: per conv the 8-b QC block codes (qc18bacc.compile.program.encode / decode, 129 legal states: empty, one or
two signed cyclic shifts).  The GEMM matrix M[cout, 9 * Cin_pad] is expand(decode(codes)) with columns ordered
(tap, input channel) and taps (kh, kw) row major (TAPS); a 1x1 conv is a 3x3 code word whose only nonzero tap is the
centre (slot 4).  The input map is zero padded by one pixel (borders are +0) and its channels padded to Cin_pad.
Stride 2 (3x3 and 1x1) runs the stride-1 3x3 wiring at input resolution and keeps the even rows and columns
(STRIDE_PHASE = (row, column) phase (0, 0)): output (i, j) is centred on input (2i, 2j).

Exactness of the fast path: the products are formed by float64 GEMM.  Every term is 0 or +/- fx(a) with
|fx| <= 2^40 - 2^29 and a lane has at most 1152 terms (9 taps x 64 groups x 2), so every partial sum in ANY order is
an integer below 2^51 < 2^53: float64 adds them exactly (GEMM uses only multiply and add).
"""
import numpy as np
import torch
import torch.nn.functional as F

from qc.structure import expand
from qc18bacc.compile.program import decode, encode

from .arith import ACC_MAX, fx

B = 8
TAPS = tuple((kh, kw) for kh in range(3) for kw in range(3))
CENTRE = 4
STRIDE_PHASE = (0, 0)


def codes(qconv):
    """8-b block codes [Cout/8, 9 * Cin_pad/8] of a QC conv (taps x groups; empty codes off-centre for 1x1)."""
    c = encode(qconv.v.cpu().numpy())                                    # [R, k*k*Cb]
    if qconv.k == 3:
        return c
    r, cb = c.shape
    out = np.zeros((r, 9, cb), np.uint8)
    out[:, CENTRE] = c
    return out.reshape(r, 9 * cb)


def matrix(cw):
    """Codes -> ternary GEMM matrix M[cout, 9 * Cin_pad] (float64 entries -1 / 0 / 1)."""
    return expand(torch.as_tensor(decode(cw), dtype=torch.float64), B)


def model_matrix(qconv):
    """The conv's own ternary matrix (qconv.matrix(), hwc) laid out as M (1x1: centre tap), float64."""
    mm = qconv.matrix().double().reshape(qconv.cout, qconv.k * qconv.k, -1)
    if qconv.k == 1:
        mm = F.pad(mm, (0, 0, CENTRE, 8 - CENTRE))
    return mm.reshape(qconv.cout, -1)


def acc(x, m, stride):
    """x [N, Cin_pad, H, W] binary16 patterns, M from matrix(), stride 1 or 2 -> acc [N, cout, H/s, W/s] int64."""
    n, c, h, w = x.shape
    ho, wo = h // stride, w // stride
    pr, pc = STRIDE_PHASE if stride > 1 else (0, 0)
    v = F.pad(fx(x).double(), (1, 1, 1, 1))
    span = lambda o, k, cnt: slice(o + k, o + k + stride * (cnt - 1) + 1, stride)   # cnt outputs from phase o, tap k
    cols = torch.cat([v[:, :, span(pr, kh, ho), span(pc, kw, wo)] for kh, kw in TAPS], 1)
    a = torch.matmul(m, cols.reshape(n, 9 * c, ho * wo)).reshape(n, -1, ho, wo)
    assert float(a.abs().max()) < ACC_MAX, "acc outside 52 b"
    return a.long()
