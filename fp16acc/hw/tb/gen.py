#!/usr/bin/env python3
"""Stimulus + bit-exact Python reference for tb_qf_pe.sv (binary16 words -> qf_fx -> a chain of NPE qf_pe).

    python3 -I fp16acc/hw/tb/gen.py --lat LAT --kb KB --accw ACC_W --npe NPE [--n 20000] [--seed 1] --out DIR

LAT, KB, ACC_W, NPE are those of the compiled bench (run_tb.sh reads them from its QF_PE_CFG line; LAT =
qf_pkg::qf_pe_lat(KB)).  Writes DIR/stim.txt (per cycle: ctl = {rst_n, valid, first, capture, shift}, then per PE: the
8 KB binary16 words and the KB 10-b codes, hex) and DIR/exp.txt (per cycle, after that cycle's clock edge, per PE:
<defined 0/1> <sh_out hex: the 8 ACC_W-bit lanes packed, lane i at bit ACC_W * i>).  Plain Python only (no numpy /
torch: it runs on the FPGA host too).  The reference is written from the definitions with plain Python integers, not
from the RTL structure:
  fx(h):  E = h[14:10], F = h[9:0], M = F if E == 0 else 1024 + F, sh = 0 if E == 0 else min(E, 30) - 1,
          fx = (-1)^h[15] * (M << sh).
  term (k, t) of block j: active iff t & 1, sign -1 iff t == 3; adds t * fx(word 8j + (i + k) % 8) to lane i.
  Input of cycle m acts at edge m + LAT if rst_n was 1 in cycles m .. m + LAT - 1 (control pipeline reset):
  valid: acc = (first ? 0 : acc) + sum (mod 2^ACC_W); capture: shadow = acc before this edge; else shift:
  shadow = sh_in before this edge (PE p + 1's shadow, 0 after the last PE).  sh_out = shadow.
Directed sections: 1152 terms of +(2^40 - 2^29) and of -(2^40 - 2^29) (both sign routes), all 129 legal codes
(qc18bacc.compile.pe_code.DEC), E = 31 / +-0 words; then random tiles / random controls / reset pulses.
"""
import argparse
import os
import random
import sys

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..")))
from qc18bacc.compile.pe_code import DEC  # noqa: E402

LEGAL = [int(v) for v in DEC if v >= 0]
assert len(LEGAL) == 129
MAXF = 0x7BFF        # largest finite binary16: fx = 2^40 - 2^29


def fx(h):
    e, f = (h >> 10) & 31, h & 1023
    mag = f if e == 0 else (1024 + f) << (min(e, 30) - 1)
    return -mag if h >> 15 else mag


def code(k1, t1, k2, t2):
    return (k1 << 7) | (t1 << 5) | (k2 << 2) | t2


def lane_sums(words, codes):
    """8 exact lane sums of one PE input (words: 8 KB binary16, codes: KB 10-b codes)."""
    s = [0] * 8
    for j, cj in enumerate(codes):
        for k, t in (((cj >> 7) & 7, (cj >> 5) & 3), ((cj >> 2) & 7, cj & 3)):
            if t & 1:
                for i in range(8):
                    v = fx(words[8 * j + (i + k) % 8])
                    s[i] += -v if t == 3 else v
    return s


class Stim:
    """Cycle list: dict(rst, v, f, c, s, w=[per PE words], cd=[per PE codes])."""

    def __init__(self, kb, npe, rng):
        self.kb, self.npe, self.rng, self.cyc = kb, npe, rng, []

    def add(self, v=0, f=0, c=0, s=0, rst=1, word=None, cd=None):
        r = self.rng
        word = word or self.rand_word
        cd = cd or self.rand_code
        self.cyc.append(dict(rst=rst, v=v, f=f, c=c, s=s,
                             w=[[word() for _ in range(8 * self.kb)] for _ in range(self.npe)],
                             cd=[[cd(r) for _ in range(self.kb)] for _ in range(self.npe)]))

    def rand_word(self):
        r = self.rng
        kind = r.random()
        sg = r.getrandbits(1) << 15
        if kind < 0.45:
            return r.getrandbits(16)
        if kind < 0.60:
            return sg | r.getrandbits(10)                               # subnormal / +-0
        if kind < 0.68:
            return sg | MAXF
        if kind < 0.76:
            return sg | 0x7C00 | r.getrandbits(10)                      # E = 31
        if kind < 0.82:
            return sg
        return sg | (r.randint(1, 30) << 10) | r.getrandbits(10)        # normal

    @staticmethod
    def rand_code(r):
        return r.choice(LEGAL) if r.random() < 0.6 else r.getrandbits(10)   # raw: trit 10 = inactive

    def drain(self, **kw):
        """npe shifts (+ a guard cycle) so every shadow reaches PE 0; inputs idle."""
        for _ in range(self.npe + 1):
            self.add(s=1, **kw)

    def signed_tile(self, n, neg):
        """n cycles where every term is +(2^40 - 2^29) (neg = 0) or its negative: per block one word sign (max
        finite or E = 31 / F = 1023) and the trit that gives the wanted product sign; then capture and drain."""
        r = self.rng
        for i in range(n):
            self.add(v=1, f=int(i == 0))
            for p in range(self.npe):
                for j in range(self.kb):
                    sg = r.getrandbits(1)
                    self.cyc[-1]["w"][p][8 * j:8 * j + 8] = [(sg << 15) | r.choice([MAXF, 0x7FFF]) for _ in range(8)]
                    t = 3 if sg ^ neg else 1
                    self.cyc[-1]["cd"][p][j] = code(r.getrandbits(3), t, r.getrandbits(3), t)
        self.add(c=1)
        self.drain()

    def tile(self, n, word=None, cd=None):
        """n accumulate cycles (first on the first), then a capture alone and a drain."""
        for i in range(n):
            self.add(v=1, f=int(i == 0), word=word, cd=cd)
        self.add(c=1)
        self.drain()


def build(kb, npe, n, rng):
    st = Stim(kb, npe, rng)
    for _ in range(3):
        st.add(rst=0, v=1, c=1, s=1)
    st.drain()
    full = 1152 // (2 * kb) + (1152 % (2 * kb) > 0)      # cycles for >= 1152 terms per lane
    st.signed_tile(full, neg=0)     # 1152 terms of +(2^40 - 2^29): (+word, +1) and (-word, -1)
    st.signed_tile(full, neg=1)     # 1152 terms of -(2^40 - 2^29): (+word, -1) and (-word, +1)
    # all 129 legal codes in every block slot of every PE (rotated start per slot)
    ncyc = len(LEGAL)
    for i in range(ncyc):
        st.add(v=1, f=int(i == 0))
        for p in range(npe):
            st.cyc[-1]["cd"][p] = [LEGAL[(i + 7 * j + 31 * p) % ncyc] for j in range(kb)]
    st.add(c=1)
    st.drain()
    # E = 31 and +-0 words only
    st.tile(8, word=lambda: rng.choice([0x0000, 0x8000, 0x7C00 | rng.getrandbits(10), 0xFC00 | rng.getrandbits(10)]))
    nd = len(st.cyc)
    # random: tiles (zero-bubble capture + first, capture during a valid gap, drain during the next tile) and
    # free-running random controls, with rare reset pulses
    while len(st.cyc) < nd + n:
        if rng.random() < 0.6:
            tl = rng.randint(1, 12)
            i = 0
            pend_shift = 0
            first = 1
            while i < tl:
                gap = rng.random() < 0.15
                cap = int(i == 0 and len(st.cyc) > nd and rng.random() < 0.8)
                if cap:
                    pend_shift = npe
                sft = int(not cap and pend_shift > 0 and rng.random() < 0.85)
                pend_shift -= sft
                if gap:
                    st.add(c=cap, s=sft, f=int(rng.random() < 0.5))   # first ignored when valid = 0
                else:
                    st.add(v=1, f=first, c=cap, s=sft)
                    first = 0
                    i += 1
        else:
            for _ in range(rng.randint(1, 30)):
                st.add(v=int(rng.random() < 0.8), f=int(rng.random() < 0.15), c=int(rng.random() < 0.1),
                       s=int(rng.random() < 0.4), rst=int(rng.random() > 0.01))
    return st.cyc


def simulate(cyc, lat, npe, acc_w, fs, fe):
    M = (1 << acc_w) - 1
    acc = [None] * npe       # per PE: list of 8 lane values, None = undefined
    shd = [None] * npe
    cov = dict(zero_bubble=0, cap_no_valid=0, shift_in_acc=0, first_no_valid=0, rst_pulse=0)
    for n, x in enumerate(cyc):
        ctl = (x["rst"] << 4) | (x["v"] << 3) | (x["f"] << 2) | (x["c"] << 1) | x["s"]
        fields = ["%02x" % ctl]
        for p in range(npe):
            fields.append("".join("%04x" % h for h in reversed(x["w"][p])))
            fields.append("%x" % sum(cj << (10 * j) for j, cj in enumerate(x["cd"][p])))
        fs.write(" ".join(fields) + "\n")
        m = n - lat
        if m >= 0 and all(cyc[q]["rst"] for q in range(m, n)):
            y = cyc[m]
            cov["zero_bubble"] += y["c"] and y["v"] and y["f"]
            cov["cap_no_valid"] += y["c"] and not y["v"]
            cov["shift_in_acc"] += y["s"] and not y["c"] and y["v"] and not y["f"]
            cov["first_no_valid"] += y["f"] and not y["v"]
            old_acc, old_shd = list(acc), list(shd)
            for p in range(npe):
                if y["v"]:
                    base = [0] * 8 if y["f"] else old_acc[p]
                    if base is not None:
                        s = lane_sums(y["w"][p], y["cd"][p])
                        acc[p] = [(base[i] + s[i]) & M for i in range(8)]
                if y["c"]:
                    shd[p] = old_acc[p]
                elif y["s"]:
                    shd[p] = old_shd[p + 1] if p + 1 < npe else [0] * 8
        if n > 0 and not x["rst"] and cyc[n - 1]["rst"]:
            cov["rst_pulse"] += 1
        fe.write(" ".join("0 0" if shd[p] is None else
                          "1 %x" % sum(v << (acc_w * i) for i, v in enumerate(shd[p])) for p in range(npe)) + "\n")
    return cov


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lat", type=int, required=True)
    ap.add_argument("--kb", type=int, required=True)
    ap.add_argument("--accw", type=int, required=True)
    ap.add_argument("--npe", type=int, required=True)
    ap.add_argument("--n", type=int, default=20000)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    assert a.npe >= 2 and a.lat >= 1 and a.kb >= 1 and a.accw >= 1
    os.makedirs(a.out, exist_ok=True)
    cyc = build(a.kb, a.npe, a.n, random.Random(a.seed))
    with open(os.path.join(a.out, "stim.txt"), "w") as fs, open(os.path.join(a.out, "exp.txt"), "w") as fe:
        cov = simulate(cyc, a.lat, a.npe, a.accw, fs, fe)
    print("QF_PE_GEN cycles %d lat %d npe %d kb %d acc_w %d n %d seed %d %s" % (
        len(cyc), a.lat, a.npe, a.kb, a.accw, a.n, a.seed, " ".join("%s %d" % kv for kv in cov.items())))
    assert all(cov.values()), "a directed control case is not covered"


if __name__ == "__main__":
    main()
