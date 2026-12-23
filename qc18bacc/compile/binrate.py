"""Measured cycle model and lane plan of the binary layer engine eng_bin and of the head stage eng_hm (hw/rd/rtl/eng_bin, eng_bl, eng_hm), shared by rdpipe
(PE counts, lanes, cost) and hw/rd/tb/export_bin.py (the generics of the bench).

Binary engine.  The PEs never stall and never skip: every pixel takes `period` = max over the PEs of their code rows (a pixel starts every `period` cycles, no
bubble, no drain: the output stages are sized by a credit so that a started pixel never waits), so the interval is data independent: the same for every image.
The window former (win) is the other server: it builds the patches of an output row from the S input rows in ROW_IN x input slices + a start-up that depends on
(K, S) and the slices per pixel NB = cin / 32 (win_pbuf bank turn-around).  An output row takes max(Wout x period, row_floor), the engine
    cycles per image = Hout x max(Wout x period, row_floor)
([M]: the bench's image interval of all 16 binary passes.  The model is data independent (the interval is the same for every image), so a held-out set of images is vacuous:
calibration = the rdpipe PE count and the maximum PE count of every pass (the window-limited point; ROW_START is FITTED from these runs), validation = other PE counts (PE-limited,
knee and window-limited), hw/rd/tb/bin_rate.sh + bin_rate.py --report: predicted vs bench interval at PE counts the fit never saw).
Compare-only passes (bc1: output = compare bit, compile/binthr.py): threshold lane eng_tl per PE, 8 comparators, no lane, no FIFO (Plan.nl = 0, `lanes` 0).
Lane stage of the other passes (bsc, bc2).  Each PE has its own lane stage (eng_bl): a finished group of 8 channels takes NS = ceil(8 / NL) slots of NL rq_lanes; the input FIFO of the stage has
DH entries; NL is the fewest lanes (the same for every PE of the layer) whose FIFO need (a cycle model of the stage, need_dh) is at most DH_MAX.  Lanes of a layer =
n x NL (every group is requantised in the lanes of the PE that finished it; no shared collector).
Head stage (b6.hm): lanes only, no PE: NG x ceil(8 / NL) cycles per pixel.
"""
import math
from dataclasses import dataclass
from functools import lru_cache

from . import i8rate as I8

SLAT = 40         # [E] cycles from a pixel start to its results being taken (PE pipeline + lanes + stream): sizes the pixel banks of eng_bits and the output FIFO credit
DH_MAX = 4        # input FIFO entries of eng_bl at most (a plan needing more takes more lanes)
NL_MAX = 8        # a group has 8 channels: one lane per channel is the most
# [M] window row floor = S x Win x NB + A_ROW x NB + B_ROW  (K, S) -> (A_ROW, B_ROW)
ROW_START = {(3, 1): (2, 11), (3, 2): (1, 5), (1, 2): (0, 0)}


def pow2(n):
    """smallest power of two >= n (1 for n <= 1)."""
    return 1 << (n - 1).bit_length() if n > 1 else 1


def segments(r0, r1, nch):
    """lpe_seq model: [(group, first chunk, last chunk, lead)] of the rows [r0, r1)."""
    out, j = [], 0
    while r0 + j < r1:
        g, c = divmod(r0 + j, nch)
        k = j
        while r0 + k + 1 < r1 and (r0 + k + 1) % nch != 0:
            k += 1
        out.append((g, c, (r0 + k) % nch, j == 0 and c > 0))
        j = k + 1
    return out


def seg_last_rows(r0, r1, nch):
    """index (within the PE) of the last row of every segment of the rows [r0, r1)."""
    out, j = [], 0
    for g, c0, c1, lead in segments(r0, r1, nch):
        j += c1 - c0 + 1
        out.append(j - 1)
    return out


def need_dh(segs_end, period, ns, pixels=48):
    """smallest input FIFO depth of eng_bl for one PE (None: the queue grows): cycle model of the FIFO / sequencer of eng_bl with a finished group at cycle
    pixel * period + row index of the segment's last row, over `pixels` pixels."""
    arr = sorted(k * period + j for k in range(pixels) for j in segs_end)
    ai, cnt, act, s, worst = 0, 0, False, 0, 0
    for t in range(pixels * period + 8 * len(segs_end) + 64):
        push = ai < len(arr) and arr[ai] == t
        if push:
            ai += 1
            worst = max(worst, cnt + 1)
        pop = act and s == ns - 1
        if not act:
            if cnt:
                act, s = True, 0
        elif s == ns - 1:
            s, act = 0, cnt > 1
        else:
            s += 1
        cnt += int(push) - int(pop)
        if cnt > 8:
            return None
    return worst


@dataclass(frozen=True)
class Plan:
    """PE split and output stage sizing of a binary engine."""
    n: int          # PEs
    period: int     # code rows of the longest PE = cycles per pixel
    nl: int         # rq_lanes per PE
    dh: int         # input FIFO entries of eng_bl
    nout: int       # groups per PE, at most
    nob: int        # pixel banks of eng_bits (cut-through credit of the next layer's window words)
    dg: int         # output group FIFO entries of eng_bl (credit)

    @property
    def gwk(self):
        return max(1, (self.nout - 1).bit_length())

    @property
    def lanes(self):
        return self.n * self.nl


@lru_cache(maxsize=None)
def plan(units, nch, n, nl=None, thr=False):
    """Plan of a layer of `units` code rows (cout / 8 x nch) of `nch` chunks on n PEs (merge rule: every PE has at least nch rows); nl: fixed lanes per PE; thr: compare-only
    pass (threshold lane, no requant lanes)."""
    blk = I8.split(units, n)
    assert min(b - a for a, b in blk) >= nch or n == 1, "merge rule ROWS >= NCH violated"
    period = max(b - a for a, b in blk)
    ends, nout = [], 0
    for r0, r1 in blk:
        ends.append([j for (g, c0, c1, lead), j in zip(segments(r0, r1, nch), seg_last_rows(r0, r1, nch)) if not lead])
        nout = max(nout, len(ends[-1]))
    if thr:
        n_l, dh = 0, [2]
    else:
        for n_l in ([nl] if nl else range(1, NL_MAX + 1)):
            ns = -(-8 // n_l)
            dh = [need_dh(e, period, ns) if e else 1 for e in ends]
            if all(d is not None and d <= DH_MAX for d in dh):
                break
        else:
            raise ValueError(f"no lane count up to {NL_MAX} keeps the input FIFO within {DH_MAX} entries")
    k = -(-SLAT // period)
    return Plan(n, period, n_l, max(max(dh), 2), nout, max(2, pow2(k + 2)), max(4, pow2(max(nout, 1) * (k + 1))))


def plan_of(p, n, nl=None):
    return plan(I8.units_of(p), p.nchunk, n, nl, p.kind == "bc1")


def max_pes(p):
    """most PEs of pass p the merge rule allows (every PE keeps at least nchunk rows): one per output group."""
    return I8.units_of(p) // p.nchunk


def row_floor(p):
    """cycles per output row of the window former of pass p (the floor of the row period)."""
    nb = p.cin // 32
    a, b = ROW_START[(p.k, p.stride)]
    return p.stride * p.Win * nb + a * nb + b


def cycles(p, n):
    """cycles per image of the binary pass p on n PEs (module header)."""
    return p.Hout * max(p.Wout * plan_of(p, n).period, row_floor(p))


def lanes(p, n):
    """rq_lanes of the engine of pass p on n PEs (0 for a compare-only pass)."""
    return plan_of(p, n).lanes


def hm_cycles(p, nl):
    """cycles per image of the head stage on nl lanes."""
    return p.Hout * p.Wout * (p.cout // 8) * -(-8 // nl)


def hm_lanes(p, T):
    """fewest lanes of the head stage whose interval is at most T."""
    return next(nl for nl in range(1, NL_MAX + 1) if hm_cycles(p, nl) <= T)
