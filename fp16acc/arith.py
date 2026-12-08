"""Arithmetic of the accelerator, bit exact and vectorised (torch int64).  This module IS the arithmetic spec.

Activations are IEEE binary16 bit patterns (held as int64 tensors with values 0 .. 0xFFFF).

fx(h): binary16 -> signed fixed point, LSB 2^-24 (the binary16 subnormal quantum), exact for every finite value:
    s = h[15], E = h[14:10], F = h[9:0];  M = F if E == 0 else 1024 + F;  sh = 0 if E == 0 else min(E, 30) - 1
    fx(h) = (-1)^s * (M << sh)   (40-bit magnitude; -0 -> 0)
  E = 31 (inf / NaN patterns) is read as E = 30: no producer writes E = 31 (lanes saturate), the hardware need not
  decode it, and reading it as the largest binade keeps fx total on all 2^16 patterns.

lane (per output channel; the folded BatchNorm, the residual add and the one rounding of a stored value):
    T = acc * Gm + ((H + fx(r)) << GS)   exact integer (at most 84 bits signed);  value = T * 2^-(24 + GS)
    y = RNE16sat(value): round to nearest, ties to even, onto binary16 including subnormals; a rounded magnitude
        above 65504 (largest finite) gives 0x7BFF and is counted as a saturation (never inf); zero is +0.
    relu lanes map a negative value to +0; signed lanes (the shortcut branch) store sign-magnitude, never -0.
  Formats: acc 52-b signed, Gm 18-b signed with 2^16 <= |Gm| < 2^17, GS 0..40 per channel, H 32-b signed in fx
  units, r any binary16 pattern (none = 0).

How T is evaluated in int64 (T itself does not fit): T = Q 2^GS + Rm with Q = floor(P / 2^GS) + S, Rm = P mod 2^GS,
P = acc * Gm, S = H + fx(r), because S 2^GS only adds S to the quotient.  P (< 2^68) is held as two limbs
P = ph 2^34 + pl, 0 <= pl < 2^34 (acc = a1 2^34 + a0: a0 Gm < 2^51, a1 Gm < 2^34).  For GS <= 34,
floor(P / 2^GS) = (ph << (34 - GS)) + (pl >> GS), with ph first clamped to +/- 2^(GS + 8): a clamped ph means
|P / 2^GS| > 2^42, so |T| 2^-GS > 2^42 - 2^41 and the result saturates either way (the clamp keeps the sign and
|Q| >= 2^40).  For GS > 34, floor(P / 2^GS) = ph >> (GS - 34) and Rm = pl + (ph mod 2^(GS - 34)) 2^34 < 2^40.
Magnitude |T| = Qm 2^GS + Rmm: T >= 0: (Q, Rm); T < 0: (-Q - 1, 2^GS - Rm) if Rm > 0 else (-Q, 0).
Rounding of |T| 2^-GS (units 2^-24): p = msb(Qm) (-1 for 0), quantum 2^sp with sp = max(p - 10, 0) (sp = 0: the
subnormal quantum); m = RNE(|T| 2^-GS / 2^sp) <= 2048, round bit / sticky from Qm's low bits and Rmm; the binary16
pattern is sp * 1024 + m (a carry of m into 2048 steps the exponent field).

head: psum[c] = sum over the pixels of fx(x[c]) (exact); logit[k] = sum_c W8[k][c] psum[c] + B[k] (exact int64).
"""
import torch

MAXF = 0x7BFF                    # largest finite binary16
ACC_MAX = 1 << 51                # |acc| < 2^51 (52-b signed)
GM_LO, GM_HI = 1 << 16, 1 << 17  # 2^16 <= |Gm| < 2^17
GS_MAX = 40
H_MAX = 1 << 31                  # |H| < 2^31 (32-b signed)
LB = 34                          # limb split of acc and P


def fx(h):
    """binary16 patterns -> fixed point (int64, units of 2^-24)."""
    e = (h >> 10) & 31
    f = h & 1023
    mag = torch.where(e == 0, f, (1024 + f) << (e.clamp(1, 30) - 1))
    return torch.where((h >> 15) & 1 == 1, -mag, mag)


def is_e31(h):
    return ((h >> 10) & 31) == 31


def _low(x, k):
    """x mod 2^k for int64 x and 0 <= k <= 62 (broadcast)."""
    return x & ((torch.ones_like(k) << k) - 1)


def quot_rem(acc, gm, gs, s):
    """T = acc Gm + (S << GS) -> (Q, Rm) with T = Q 2^GS + Rm, 0 <= Rm < 2^GS (Q clamped only where T saturates)."""
    p0 = (acc & ((1 << LB) - 1)) * gm
    pl = p0 & ((1 << LB) - 1)
    ph = (acc >> LB) * gm + (p0 >> LB)
    lo = gs <= LB
    up = (LB - gs).clamp(min=0)
    dn = (gs - LB).clamp(min=0)
    lim = torch.ones_like(gs) << (gs + 8).clamp(max=LB + 8)
    q_lo = (torch.maximum(torch.minimum(ph, lim), -lim) << up) + (pl >> gs.clamp(max=LB))
    q = torch.where(lo, q_lo, ph >> dn) + s
    rm = torch.where(lo, _low(pl, gs.clamp(max=LB)), pl + (_low(ph, dn) << LB))
    return q, rm


def rne16sat(q, rm, gs, relu):
    """(Q, Rm, GS) of T = Q 2^GS + Rm -> (binary16 patterns of T 2^-(24 + GS), saturation mask)."""
    neg = q < 0
    qm = torch.where(neg, torch.where(rm > 0, -q - 1, -q), q)
    rmm = torch.where(neg & (rm > 0), (torch.ones_like(gs) << gs) - rm, rm)
    p = torch.frexp(qm.double()).exponent.long() - 1                  # msb; qm < 2^53 is exact in float64
    sp = (p - 10).clamp(min=0)
    m = qm >> sp
    g1 = (gs - 1).clamp(min=0)
    s1 = (sp - 1).clamp(min=0)
    rb = torch.where(sp >= 1, (qm >> s1) & 1, torch.where(gs >= 1, (rmm >> g1) & 1, 0))
    sticky = torch.where(sp >= 1, (_low(qm, s1) != 0) | (rmm != 0), (gs >= 1) & (_low(rmm, g1) != 0))
    m = m + (rb & (sticky.long() | (m & 1)))
    bits = sp * 1024 + m
    sat = bits > MAXF
    bits = bits.clamp(max=MAXF)
    if relu:
        bits = torch.where(neg, 0, bits)
    else:
        bits = torch.where(neg & (bits != 0), bits | 0x8000, bits)
    return bits, sat


def lane(acc, gm, gs, h, r, relu):
    """acc (int64), per-channel gm / gs / h (int64, broadcast), r (binary16 patterns or None), relu (bool)
    -> (binary16 patterns, saturation mask)."""
    assert int(acc.abs().max()) < ACC_MAX, "acc outside 52 b"
    assert int(gm.abs().min()) >= GM_LO and int(gm.abs().max()) < GM_HI, "Gm outside [2^16, 2^17)"
    assert int(gs.min()) >= 0 and int(gs.max()) <= GS_MAX, "GS outside 0..40"
    assert int(h.abs().max()) < H_MAX, "H outside 32 b"
    q, rm = quot_rem(acc, gm, gs, h if r is None else h + fx(r))
    return rne16sat(q, rm, gs, relu)


def head(x, w8, b):
    """Final map x [N, C, H, W] (binary16 patterns), W8 [K, C] and B [K] (int64) -> (psum [N, C], logit [N, K])."""
    psum = fx(x).sum((2, 3))
    return psum, psum @ w8.T + b
