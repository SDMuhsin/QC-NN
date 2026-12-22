"""Params-fetch protocol of qb_prm (hw/rtl/qb_seq.sv) on the model's tile times: a static order is only executable when
every (pass, ct) parameter set is in its staging register when its first job uses it.

Not covered by the cycle model (list_schedule): the three consumers (fused: 2 staging registers, wide: 1, T2: 1) are
filled from ONE bank port, one row per cycle (fused / wide set = 4 rows, T2 set = 1 row), arbiter priority T2 > fused >
wide; a consumer requests its next set only when a staging register is free (the previous set's last use, seen 2 cycles
ahead).  Orders that put many short fused tiles (b2.sc: one 4-row set per 4 cycles) between T2 tiles (b2.c1: one set per
2 cycles) starve the fused fetch: qb_prm sets err ("set not valid at its use"), logits stay exact and the chip bench
reports `err 1` (P2: found by bisecting a 3,637-cycle annealed order on the bench).

Event times of the model: a fused / wide set is used at the tile's drain start ds, a T2 set at its capture ce, each plus a
fixed offset of the RTL pipeline; the offsets (OFF) are calibrated on the bench: the first err of order k358 (P2 bench
log) fires at cycle 881 = the first use (model ds 880) + 1 of the first set the emulation flags.  `check` additionally
requires every neighbouring offset pair (MARGIN) to be clean, so the verdict does not hang on a one-cycle calibration error.
"""
import itertools

from . import cycles as Cy
from . import tables as TB

NR = TB.NR                                    # rows per set: f, w, t
NB = dict(f=2, w=1, t=1)                      # staging registers
PRIO = "twf"                                  # arbiter: T2 > fused > wide
OFF = dict(f=1, w=1, t=-2)                    # use time - model event time (fused / wide: ds, T2: ce)
MARGIN = [dict(f=OFF["f"] + a, w=OFF["w"] + a, t=OFF["t"] + b) for a, b in itertools.product((-1, 0, 1), repeat=2)]


def use_sets(prog, order, tim, img, off):
    """per consumer: the sets of the fetch list in use order, [first use, last use, uses, tag] (times of image img)."""
    T = Cy.tile_list(prog)[0]
    sets = {c: [] for c in "fwt"}
    for t in order:
        p = prog.passes[T[t]["pi"]]
        c = TB.consumer(p)
        tag = (0 if p.kind == "hm" else T[t]["cg"], T[t]["pi"])
        u = int(tim["ce" if c == "t" else "ds"][img][t]) + off[c]
        s = sets[c]
        if s and s[-1][3] == tag:
            s[-1][1] = u
            s[-1][2] += 1
        else:
            s.append([u, u, 1, tag])
    return sets


def violations(sets):
    """simulate the bank port cycle by cycle against the use times; the sets not valid at their first use / landing in a
    register still in use."""
    rf = dict(f=0, w=0, t=0)
    row = dict(f=0, w=0, t=0)
    free = dict(f=0, w=0, t=0)
    ready = {c: [None] * len(sets[c]) for c in "fwt"}
    first = {c: [None] * len(sets[c]) for c in "fwt"}
    for now in range(max(s[1] for c in "fwt" for s in sets[c]) + 1):
        for c in "fwt":
            while free[c] < len(sets[c]) and sets[c][free[c]][1] - 1 <= now:        # last use - 2, visible one cycle later
                free[c] += 1
        for c in PRIO:
            if rf[c] < len(sets[c]) and rf[c] < free[c] + NB[c]:
                if row[c] == 0:
                    first[c][rf[c]] = now
                if row[c] == NR[c] - 1:
                    ready[c][rf[c]] = now + TB.PRM_LAT
                    row[c], rf[c] = 0, rf[c] + 1
                else:
                    row[c] += 1
                break
    bad = []
    for c in "fwt":
        for i, s in enumerate(sets[c]):
            if ready[c][i] is None or ready[c][i] > s[0]:
                bad.append((c, i, s[3], "set not valid at its first use", ready[c][i], s[0]))
            if i >= NB[c] and first[c][i] is not None and first[c][i] + 2 < sets[c][i - NB[c]][1] + 1:
                bad.append((c, i, s[3], "landing in a register still in use", first[c][i], sets[c][i - NB[c]][1]))
    return bad


def check(prog, order, tim, n, offsets=None):
    """violations of the fetch protocol on images 0..n-1 for the offsets (default: OFF and every pair of MARGIN); [] = ok."""
    out = []
    for off in offsets or MARGIN:
        for img in range(n):
            out += [(img, off) + v for v in violations(use_sets(prog, order, tim, img, off))]
            if out:
                return out
    return out
