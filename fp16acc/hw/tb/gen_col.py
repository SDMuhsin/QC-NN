#!/usr/bin/env python3
"""Vectors of tb_qf_col.sv: the one vector-file writer of every source, the column reference, and source A (random +
directed streams; plain Python: it also runs on the FPGA host, python 3.6, no numpy / torch).

    python3 -I fp16acc/hw/tb/gen_col.py --rows ROWS --kb KB --accw ACC_W --lat LAT [--n 6000] [--seed 1] --out DIR

ROWS, KB, ACC_W, LAT are those of the compiled bench (its QF_COL_CFG line; LAT = qf_pkg::qf_col_lat(KB)).
Vector files (one format for every source: the bench does not know where they come from):
  DIR/stim.txt  line 1 "<ROWS> <KB> <ACC_W> <LAT>" (the bench refuses vectors made for another configuration), then per
                cycle "<ctl> <cd> <window>" (hex): ctl = {rst_n, valid, first, capture, shift}, cd = 9 x 8-b block codes
                (block j at bit 8 j), window = 3 x (ROWS+2) x 8 binary16 words, word ((wr (ROWS+2) + wc) 8 + n) at bit
                16 x its index (the bench expands them with qf_fx into the column's win).
  DIR/exp.txt   per cycle, after its clock edge: "<defined 0/1> <sh_out hex>" (PE 0's shadow, lane i at bit ACC_W i).
Reference: gen.Chain (the qf_pe chain, latency LAT) whose PE p takes, for block j = 3 kh + kw, the 8 words of window
row kh, column p + kw, with the 10-b code DEC[cd_j] (qc18bacc pe_code: what qbc_dec computes); lane sums by
gen.lane_sums (fp16acc.oracle).
Source A: reset pulses; 1152 terms of +(2^40 - 2^29) and of -(2^40 - 2^29) per lane; all 129 legal codes in every
slot; E = 31 / +-0 windows; a one-hot window walk (every window word alone, its block named by a (shift, sign) code
that is distinct per block, at an exponent distinct per cycle of the tile: a word reaching any other (PE, block,
channel) changes a PE lane's sum); then gen.Stim.random (random tiles, bubbles, captures without valid, zero-bubble
tile switches, full drains, free random controls, reset pulses) with random legal codes and windows mixing normal /
subnormal / max-finite / E = 31 / +-0 words.
"""
import argparse
import os
import random
import sys

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..")))
from fp16acc.hw.tb.gen import MAXF, Chain, Stim, count, coverage, lane_sums, pack  # noqa: E402
from qc18bacc.compile.pe_code import DEC, STATES  # noqa: E402

LEGAL8 = [c for c in range(256) if DEC[c] >= 0]          # the 129 legal 8-b block codes
assert len(LEGAL8) == 129


def state_code(st):
    """8-b block code of a QC block state (pe_code.STATES)."""
    return STATES.index(tuple(st))


class ColStim(Stim):
    """gen.Stim with the column's data per cycle: one window (win) and 9 block codes (cd)."""

    def data(self, word, cd):
        r = self.rng
        return dict(win=[word() for _ in range(24 * (self.npe + 2))], cd=[cd(r) for _ in range(9)])

    @staticmethod
    def rand_code(r):
        return r.choice(LEGAL8)

    def put(self, win=None, cd=None, **ctl):
        """One cycle with the given window / codes (None: random)."""
        self.add(**ctl)
        if win is not None:
            self.cyc[-1]["win"] = win
        if cd is not None:
            self.cyc[-1]["cd"] = cd


def groups(st, grp):
    """Feed groups as the chip does: group = list of (win, cd), one per input channel group g; a group takes
    max(G, ROWS) cycles, input g at cycle g (first at 0, valid while g < G); the drain of the previous group rides
    on its first ROWS cycles (capture at 0, shift at 1 .. ROWS-1); a drain-only group at the end.  Returns the
    capture cycle of every group (its pixel k is on sh_out after the edge of cycle capture + LAT + k)."""
    caps = []
    for i, g in enumerate(list(grp) + [[]]):
        for c in range(max(len(g), st.npe)):
            if c == 0 and i > 0:
                caps.append(len(st.cyc))
            w, cd = g[c] if c < len(g) else (None, None)
            st.put(win=w, cd=cd, v=int(c < len(g)), f=int(c == 0 and len(g) > 0), c=int(c == 0 and i > 0),
                   s=int(0 < c < st.npe and i > 0))
    return caps


def signed_groups(st, neg, n=64):
    """n cycles (18 terms per lane each: 64 -> 1152) whose every term is +(2^40 - 2^29) (neg = 0) or its negative:
    per window row one word sign (max finite or E = 31 / F = 1023), block j a two-term code whose trits give the
    wanted product sign with the sign of its window row."""
    r, nw = st.rng, 8 * (st.npe + 2)
    two = {t: [state_code(s) for s in STATES if len(s) == 2 and s[0][1] == t and s[1][1] == t] for t in (1, -1)}
    grp = []
    for _ in range(n):
        sg = [r.getrandbits(1) for _ in range(3)]
        win = [(sg[q // nw] << 15) | r.choice([MAXF, 0x7FFF]) for q in range(3 * nw)]
        grp.append((win, [r.choice(two[-1 if sg[j // 3] ^ neg else 1]) for j in range(9)]))
    return groups(st, [grp])


def onehot_walk(st):
    """Every window word alone nonzero once, ROWS words per group (one per cycle; at cycle c the word is +2^(c-6), E =
    c + 9, fx = 2^(c+18): the bits of a lane sum name the cycles that reached it); block j has the one-term code
    (shift j mod 8, sign + except block 8: -), distinct per block, so the lane and sign of a hit name the block."""
    nwin = 24 * (st.npe + 2)
    one = [state_code([(j % 8, -1 if j == 8 else 1)]) for j in range(9)]
    grp = []
    for q in range(nwin):
        win = [0] * nwin
        win[q] = (q % st.npe + 9) << 10
        grp.append((win, one))
    return groups(st, [grp[i:i + st.npe] for i in range(0, nwin, st.npe)])


def col_sums(rows):
    """sums(y, p) of gen.Chain for the column: PE p's words by the wiring rule, codes by DEC."""
    def sums(y, p):
        words = [y["win"][((j // 3) * (rows + 2) + p + j % 3) * 8 + n] for j in range(9) for n in range(8)]
        return lane_sums(words, [DEC[c] for c in y["cd"]])
    return sums


def write(cyc, rows, kb, acc_w, lat, out, expect=None):
    """DIR/stim.txt + DIR/exp.txt of a cycle list.  Expected values: the reference (gen.Chain); with expect = {cycle:
    8 lanes} (another derivation of the same stream, source B) exp.txt carries those only, and each is asserted equal to
    the reference.  Returns (control coverage, defined exp lines)."""
    os.makedirs(out, exist_ok=True)
    ch, sums, cov, ndef = Chain(lat, rows, acc_w), col_sums(rows), coverage(), 0
    mask = (1 << acc_w) - 1
    with open(os.path.join(out, "stim.txt"), "w") as fs, open(os.path.join(out, "exp.txt"), "w") as fe:
        fs.write("%d %d %d %d\n" % (rows, kb, acc_w, lat))
        for n, x in enumerate(cyc):
            ctl = (x["rst"] << 4) | (x["v"] << 3) | (x["f"] << 2) | (x["c"] << 1) | x["s"]
            fs.write("%02x %x %s\n" % (ctl, sum(c << (8 * j) for j, c in enumerate(x["cd"])),
                                       "".join("%04x" % h for h in reversed(x["win"]))))
            count(cov, ch.step(x, sums), x, cyc[n - 1] if n else None)
            e = ch.shd[0]
            if expect is not None:
                e = expect.get(n)
                if e is not None:
                    e = [v & mask for v in e]
                    assert e == ch.shd[0], "cycle %d: source B %s != the reference %s" % (n, e, ch.shd[0])
            ndef += e is not None
            fe.write(pack(e, acc_w) + "\n")
    return cov, ndef


def build(rows, n, rng):
    st = ColStim(9, rows, rng)
    for _ in range(3):
        st.add(rst=0, v=1, c=1, s=1)
    st.drain()
    signed_groups(st, neg=0)
    signed_groups(st, neg=1)
    groups(st, [[(None, [LEGAL8[(i + 7 * j) % 129] for j in range(9)]) for i in range(129)]])
    st.tile(8, word=lambda: rng.choice([0x0000, 0x8000, 0x7C00 | rng.getrandbits(10), 0xFC00 | rng.getrandbits(10)]))
    onehot_walk(st)
    st.random(n)
    st.drain()
    return st.cyc


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rows", type=int, required=True)
    ap.add_argument("--kb", type=int, required=True)
    ap.add_argument("--accw", type=int, required=True)
    ap.add_argument("--lat", type=int, required=True)
    ap.add_argument("--n", type=int, default=6000)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    assert a.kb == 9 and a.rows >= 2 and a.lat >= 1 and a.accw >= 1
    cyc = build(a.rows, a.n, random.Random(a.seed))
    cov, ndef = write(cyc, a.rows, a.kb, a.accw, a.lat, a.out)
    print("QF_COL_GEN A cycles %d defined %d lat %d rows %d kb %d acc_w %d n %d seed %d %s" % (
        len(cyc), ndef, a.lat, a.rows, a.kb, a.accw, a.n, a.seed, " ".join("%s %d" % kv for kv in cov.items())))
    assert all(cov.values()), "a directed control case is not covered"


if __name__ == "__main__":
    main()
