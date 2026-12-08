"""Slow references in plain Python int / fractions.Fraction, used only by the test suite (selftest*).

They restate the arithmetic from the IEEE binary16 definition, independently of fp16acc.arith:
  fx(h)        value of the pattern (E = 31 read as E = 30) times 2^24, from Fraction arithmetic;
  rne16sat     nearest entry of the table of all non-negative finite binary16 values (+ 65536 as the overflow
               neighbour), ties to the even pattern; 65536 chosen -> 0x7BFF and a saturation;
  lane         T = acc Gm + ((H + fx(r)) << GS), rne16sat(T, 24 + GS);
  pe_lane      the PE's view of one 10-b decoded block code: term (k, t) adds t * a[(i + k) mod 8] to lane i.
"""
from bisect import bisect_right
from fractions import Fraction

MAXF = 0x7BFF


def fx(h):
    s, e, f = h >> 15, (h >> 10) & 31, h & 1023
    e = min(e, 30)
    v = Fraction(f, 1024) * Fraction(2) ** -14 if e == 0 else (1 + Fraction(f, 1024)) * Fraction(2) ** (e - 15)
    v *= 2 ** 24
    assert v.denominator == 1
    return -int(v) if s else int(v)


_TABLE = [(fx(h), h) for h in range(MAXF + 1)] + [(65536 * 2 ** 24, MAXF + 1)]
_KEYS = [k for k, _ in _TABLE]


def rne16sat(t, n, relu):
    """Integer T, n >= 24 -> (binary16 pattern of T 2^-n, saturated)."""
    a = abs(t)
    sh = n - 24
    i = bisect_right(_KEYS, a >> sh) - 1                     # table value k <= a 2^-sh  <=>  k <= floor(a 2^-sh)
    if i == len(_TABLE) - 1:
        bits = MAXF + 1
    else:
        (lo, blo), (hi, bhi) = _TABLE[i], _TABLE[i + 1]
        c = 2 * a - ((lo + hi) << sh)                          # sign of a 2^-sh - (lo + hi) / 2
        bits = blo if c < 0 or (c == 0 and blo % 2 == 0) else bhi
    sat = bits > MAXF
    bits = min(bits, MAXF)
    if t < 0:
        bits = 0 if relu or bits == 0 else bits | 0x8000
    return bits, sat


def lane(acc, gm, gs, h, r, relu):
    return rne16sat(acc * gm + ((h + fx(r)) << gs), 24 + gs, relu)


def pe_lane(pe, a):
    """10-b PE code {k1, t1, k2, t2} and 8 integers a -> the 8 lane sums (trit 01 = +1, 11 = -1, 00 = none)."""
    trit = {0: 0, 1: 1, 3: -1}
    out = [0] * 8
    for k, t in (((pe >> 7) & 7, trit[(pe >> 5) & 3]), ((pe >> 2) & 7, trit[pe & 3])):
        for i in range(8):
            out[i] += t * a[(i + k) % 8]
    return out
