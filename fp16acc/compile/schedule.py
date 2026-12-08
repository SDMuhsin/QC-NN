"""Schedule: the command stream the chip's sequencer issues, computed from the layer descriptors only.

Pass with descriptor D: G, R, H = W = 4 << HL (input), s = stride2, NT = 2 if W == 32 else 1 (tiles of 16 pixels),
NP = min(W, 16) (laned pixels of a tile), Hout = H >> s.  Groups in order: for y in 0, 1 + s, 2 (1 + s), .. < H: for
t < NT: for r < R.  A group takes GL = max(G, 16) consecutive cycles c = 0 .. GL - 1; after the last group one flush
group of 16 cycles.  One record (Cmd) per active cycle:
  chunk part, c < G (never in the flush group): pe_valid = 1, pe_first = (c == 0); rd_en = 1, rd_map = D.src,
      rd_word[k] = (c H + y - 1 + k) mod 256, rd_rmask[k] = (0 <= y - 1 + k < H) (window row k = map row y - 1 + k),
      rd_tile = t, rd_hl = HL; w_addr = wbase + r G + c.
  drain part, c < 16 of every group but the first of the pass, for the PREVIOUS group (y', t', r') (the flush group
      drains the last group): pe_capture = (c == 0), pe_shift = (1 <= c <= 15);
      ln_vld = (c < NP and (s == 0 or c even));
      with ln_vld: tag = {last, map D.dst, word r' Hout + (y' >> s), col (16 t' + c) >> s}, ln_relu = D.relu,
      p_addr = pbase + r', and iff D.res_en a residual pixel read rs_map = D.res, rs_word = r' H + y',
      rs_col = 16 t' + c;
      tag_last = 1 only on the last ln_vld cycle of the flush group.
Every field whose enable is 0 is 0.  Between passes a BARRIER marker (the RTL waits until the tag.last write is
readable: length not modelled); after the barrier of the pass with D.last a HEAD marker.
Active cycles per image = sum over passes of (groups * GL + 16).  The timeout bound adds a stated allowance per
barrier and for the head, and doubles the sum.
"""
from typing import NamedTuple

from . import faults
from .layout import LAYER, NWORD, unpack_desc

ROWS = 16                      # PEs = pixels of a tile = drain length
CYCLE, BARRIER, HEAD = 0, 1, 2
BARRIER_ALLOW = 256            # cycles allowed per barrier in the timeout (write latency + pipeline refill)
HEAD_ALLOW = 16384             # cycles allowed for the head (pool reads 1 024 + FC 6 400 MAC cycles + logit stream)
TIMEOUT_FACTOR = 2


class Cmd(NamedTuple):
    kind: int
    pas: int
    c: int
    pe_valid: int = 0
    pe_first: int = 0
    rd_en: int = 0
    rd_map: int = 0
    rd_word: tuple = (0, 0, 0)
    rd_rmask: tuple = (0, 0, 0)
    rd_tile: int = 0
    rd_hl: int = 0
    w_addr: int = 0
    pe_capture: int = 0
    pe_shift: int = 0
    ln_vld: int = 0
    tag_last: int = 0
    tag_map: int = 0
    tag_word: int = 0
    tag_col: int = 0
    ln_relu: int = 0
    p_addr: int = 0
    rs_en: int = 0
    rs_map: int = 0
    rs_word: int = 0
    rs_col: int = 0


def descriptors(table):
    """Layer table {addr: descriptor word} (as loaded by the host) -> descriptors up to the one with last = 1."""
    out = []
    while not out or not out[-1].last:
        assert len(out) < 1 << 5, "no descriptor with last = 1"
        out.append(unpack_desc(table[len(out)]))
    return out


def geometry(d):
    s = d.stride2
    rows = range(1 if s and faults.on("stride2_odd_rows") else 0, d.H, 1 + s)
    return [(y, t, r) for y in rows for t in range(2 if d.H == 32 else 1) for r in range(d.R)]


def group_len(d):
    return max(d.G, ROWS)


def pass_cycles(d):
    return len(geometry(d)) * group_len(d) + ROWS


def active_cycles(descs):
    return sum(pass_cycles(d) for d in descs)


def timeout(descs):
    return TIMEOUT_FACTOR * (active_cycles(descs) + len(descs) * BARRIER_ALLOW + HEAD_ALLOW)


def chunk(d, y, t, r, c):
    H = d.H
    return dict(pe_valid=1, pe_first=int(c == 0), rd_en=1, rd_map=d.src,
                rd_word=tuple((c * H + y - 1 + k) % NWORD for k in range(3)),
                rd_rmask=tuple(int(0 <= y - 1 + k < H) for k in range(3)), rd_tile=t, rd_hl=d.hl,
                w_addr=d.wbase + (c * d.R + r if faults.on("wgt_rg_swap") else r * d.G + c))


def drain(d, prev, c, flush):
    y, t, r = prev
    s, H = d.stride2, d.H
    out = dict(pe_capture=int(c == 0), pe_shift=int(c > 0))
    laned = [k for k in range(min(H, ROWS)) if not s or k % 2 == 0]
    if c in laned:
        out.update(ln_vld=1, tag_last=int(flush and c == laned[-1]), tag_map=d.dst, tag_word=r * (H >> s) + (y >> s),
                   tag_col=(16 * t + c) >> s, ln_relu=d.relu, p_addr=d.pbase + r)
        if d.res_en:
            out.update(rs_en=1, rs_map=d.src if faults.on("residual_map") else d.res, rs_word=r * H + y,
                       rs_col=16 * t + c)
    return out


def pass_commands(i, d):
    groups = geometry(d)
    gl = group_len(d)
    for n, grp in enumerate(groups + [None]):
        prev = groups[n - 1] if n else (grp if faults.on("first_drain") else None)
        for c in range(gl if grp else ROWS):
            f = chunk(d, *grp, c) if grp and c < d.G else {}
            if prev and c < ROWS:
                f.update(drain(d, prev, c, grp is None))
            yield Cmd(CYCLE, i, c, **f)
    yield Cmd(BARRIER, i, 0)


def commands(descs):
    """Descriptors -> the command stream of one image: per pass its cycles and a barrier, then the head marker."""
    for i, d in enumerate(descs):
        yield from pass_commands(i, d)
    assert descs[-1].last
    yield Cmd(HEAD, len(descs) - 1, 0)


def from_table(writes):
    """Host-write list -> descriptors, reading back only the LAYER writes."""
    return descriptors({a: v for sel, a, v in writes if sel == LAYER})
