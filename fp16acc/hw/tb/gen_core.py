#!/usr/bin/env python3
"""Vectors of tb_qf_core.sv: the one vector-file writer of every source, the core reference, and source A (random +
directed streams; plain Python: it also runs on the FPGA host, python 3.6, no numpy / torch).

    python3 -I fp16acc/hw/tb/gen_core.py --lat LAT --col-lat CL --lane-lat LL [--n 6000] [--seed 1] --out DIR

LAT, CL, LL are those of the compiled bench (its QF_CORE_CFG line: qf_core_lat(), qf_col_lat(9), qf_lane_lat()).
Vector files (one format for every source: the bench does not know where they come from):
  DIR/stim.txt  line 1 "<LAT> <CL> <LL> <N>", then N cycle lines "<ctl> <ln_tag> <cd> <win16> <ln_par> <ln_res>" (hex):
                ctl = {rst_n, pe_valid, pe_first, pe_capture, pe_shift, ln_vld, ln_relu}; cd = 9 x 8-b block codes
                (block j at bit 8 j); win16 = 432 binary16 words, word ((wr 18 + wc) 8 + n) at bit 16 x its index ("0"
                in a cycle without pe_valid); ln_par = 8 x 56-b {gm, gs, h} (channel i at bit 56 i); ln_res = 8 x 16 b.
  DIR/exp.txt   line 1 = stim's line 1, then per cycle, after its clock edge: "<y_vld> <y_sat> <y_tag hex> <y hex>"
                (y_sat / y_tag / y are 0 where y_vld is 0: not compared).
Reference: the PE chain is gen.Chain over the column (gen_col.col_sums) with latency CL + 1 (qf_core's input register,
then qf_col); ln_vld of cycle m reads PE 0's shadow after cycle m + CL + 1 and gives y_vld at cycle m + LAT - 1 (LAT
registers, each cleared by rst_n: no reset in cycles m .. m + LAT - 1); y per channel i = fp16acc.oracle.lane(shadow
lane i as a signed ACC_W-bit value, gm_i, gs_i, h_i, ln_res channel i, ln_relu); y_sat = OR of the 8 saturations.
A laned cycle whose shadow the reference cannot know (an accumulation cut by a reset) has its ln_vld removed.
Source A: reset cycles with every control and ln_vld on; 1152 terms of +(2^40 - 2^29) and of -(2^40 - 2^29) per lane,
drained with one saturating lane / all 8 saturating / random parameters; all 129 legal codes; E = 31 / +-0 windows; a
tag walk (every tag bit alone 1 and alone 0); a reset in the middle of a laned drain; back-to-back groups of G = 1 ..
20 with ln_vld on a random 75 % of the drain cycles; then gen.Stim.random (tiles, bubbles, free controls, reset pulses)
with ln_vld on 70 % of the capture / shift cycles.  Every cycle carries random lane parameters over the full formats
(gm any 18-b value, gs 0..40, h any 32-b value, residual any pattern or none, relu 0 / 1, tag any 16 b) and random
legal codes / windows (normal / subnormal / max finite / E = 31 / +-0 words).
"""
import argparse
import os
import random
import sys

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..")))
from fp16acc.hw.tb.gen import Chain, count, coverage, rand_word  # noqa: E402
from fp16acc.hw.tb.gen_col import LEGAL8, ColStim, col_sums, groups, signed_groups  # noqa: E402
from fp16acc.oracle import lane  # noqa: E402

ROWS, KB, ACC_W = 16, 9, 52                     # qf_core's column
GMW, GSW, HW, GS_MAX = 18, 6, 32, 40            # lane parameter entry {gm, gs, h}
ENTRY = GMW + GSW + HW
EXTREME = 1152 * ((1 << 40) - (1 << 29))        # |lane sum| of the 1152-term sections


def pack_par(par):
    """8 x (gm, gs, h) -> the 448-b ln_par word (channel i at bit 56 i, two's complement fields)."""
    return sum((((gm & ((1 << GMW) - 1)) << (GSW + HW)) | (gs << HW) | (h & ((1 << HW) - 1))) << (ENTRY * i)
               for i, (gm, gs, h) in enumerate(par))


def unpack_par(w):
    out = []
    for i in range(8):
        e = w >> (ENTRY * i)
        gm, gs, h = (e >> (GSW + HW)) & ((1 << GMW) - 1), (e >> HW) & ((1 << GSW) - 1), e & ((1 << HW) - 1)
        out.append((gm - ((gm >> (GMW - 1)) << GMW), gs, h - ((h >> (HW - 1)) << HW)))
    return out


def signed_acc(v):
    return v - ((v >> (ACC_W - 1)) << ACC_W)


def rand_ln(r):
    """Random lane operands of one cycle: 40 % of the cycles over the full formats, the others in the chip's ranges
    (|gm| in [2^16, 2^17), gs 20..40, h of any magnitude: mostly unsaturated outputs on random windows)."""
    full, par = r.random() < 0.4, []
    for _ in range(8):
        if full:
            gm, gs, h = r.getrandbits(GMW) - (1 << (GMW - 1)), r.randint(0, GS_MAX), r.getrandbits(HW) - (1 << (HW - 1))
        else:
            gm, gs = r.choice((1, -1)) * r.randrange(1 << 16, 1 << 17), r.randint(20, GS_MAX)
            h = (r.getrandbits(HW) - (1 << (HW - 1))) >> r.randrange(32)
        par.append((gm, gs, h))
    res = 0 if r.random() < 0.2 else sum(rand_word(r) << (16 * i) for i in range(8))
    return dict(tag=r.getrandbits(16), relu=r.getrandbits(1), par=pack_par(par), res=res)


class CoreStim(ColStim):
    """gen_col.ColStim with the lane operands of qf_core per cycle: ln_vld (l), tag, relu, par (448 b), res (128 b)."""

    def data(self, word, cd):
        d = ColStim.data(self, word, cd)
        d.update(l=0, **rand_ln(self.rng))
        return d

    def lane_drain(self, cap, mk=None, drop=0.0):
        """ln_vld on the ROWS drain cycles from cap (a capture, then shifts), except a `drop` fraction; mk(k) -> fields
        of drain cycle k."""
        for k in range(ROWS):
            x = self.cyc[cap + k]
            assert x["c"] if k == 0 else x["s"]
            x["l"] = int(self.rng.random() >= drop)
            if mk:
                x.update(mk(k))


def extreme_ln(r):
    """Drain cycle k of a 1152-term section: k % 3 = 0: only channel k % 8 saturates (gm max, gs 0; the others gm 0, h
    0, no residual); 1: all 8 saturate; 2: random operands."""
    def mk(k):
        if k % 3 == 2:
            return rand_ln(r)
        if k % 3 == 0:
            par = [((1 << 17) - 1, 0, r.getrandbits(31)) if i == k % 8 else (0, r.randint(0, GS_MAX), 0) for i in range(8)]
            return dict(par=pack_par(par), res=0, relu=r.getrandbits(1))
        par = [(r.choice(((1 << 17) - 1, -(1 << 17), -(1 << 16))), 0, r.getrandbits(32) - (1 << 31)) for _ in range(8)]
        return dict(par=pack_par(par), relu=r.getrandbits(1))
    return mk


def build(n, lat, rng):
    st = CoreStim(KB, ROWS, rng)
    for _ in range(3):
        st.add(rst=0, v=1, c=1, s=1)
        st.cyc[-1]["l"] = 1
    st.drain()
    for neg in (0, 1):
        st.lane_drain(signed_groups(st, neg)[0], extreme_ln(rng))
    st.lane_drain(groups(st, [[(None, [LEGAL8[(i + 7 * j) % 129] for j in range(9)]) for i in range(129)]])[0])
    cap = len(st.cyc) + 8
    st.tile(8, word=lambda: rng.choice([0x0000, 0x8000, 0x7C00 | rng.getrandbits(10), 0xFC00 | rng.getrandbits(10)]))
    st.lane_drain(cap)
    for inv in (0, 0xFFFF):                                  # tag walk
        cap = len(st.cyc) + 3
        st.tile(3)
        st.lane_drain(cap, lambda k: dict(tag=(1 << k) ^ inv))
    cap = len(st.cyc) + 4                                    # a reset in the middle of a laned drain
    st.tile(4)
    st.lane_drain(cap)
    st.cyc[cap + 5]["rst"] = 0
    for cap in groups(st, [[(None, None)] * g for g in (1, 8, 16, 20, 3, 16, 2)]):
        st.lane_drain(cap, drop=0.25)
    start = len(st.cyc)
    st.random(n)
    for x in st.cyc[start:]:
        x["l"] = int((x["c"] or x["s"]) and rng.random() < 0.7)
    st.drain()
    for _ in range(lat + 1):
        st.add()
    return st.cyc


def out_coverage():
    return dict(sat_none=0, sat_one=0, sat_some=0, sat_all=0, relu_neg=0, neg_y=0, ext1152=0, rst_kill=0, tag_bits=0)


def write(cyc, lat, col_lat, lane_lat, out, expect=None):
    """DIR/stim.txt + DIR/exp.txt of a cycle list (dicts rst, v, f, c, s, cd, win, l, tag, relu, par, res; win None =
    not driven).  With expect = {cycle m: (y, tag, sat, 8 shadow lanes)} (another derivation of the same stream,
    source B) every laned cycle must be in it and equal the reference.  Returns (control coverage, output coverage,
    laned outputs compared, ln_vld removed)."""
    assert lat == col_lat + lane_lat + 3, "qf_core_lat = qf_col_lat + qf_lane_lat + 3 (qf_core's stages)"
    assert cyc and not cyc[0]["rst"], "the stream starts with a reset (defines y_vld)"
    pe, ncyc = col_lat + 1, len(cyc)
    ch, sums, cov = Chain(pe, ROWS, ACC_W), col_sums(ROWS), coverage()
    shd = []
    for n, x in enumerate(cyc):
        count(cov, ch.step(x, sums), x, cyc[n - 1] if n else None)
        shd.append(ch.shd[0])
    last_rst, lr = [], -1
    for n, x in enumerate(cyc):
        lr = n if not x["rst"] else lr
        last_rst.append(lr)
    ocov, removed, laned = out_coverage(), 0, {}
    tag1 = tag0 = 0
    for m, x in enumerate(cyc):
        if not x["l"]:
            continue
        n = m + lat - 1
        assert n < ncyc, "a laned cycle within LAT of the end"
        if last_rst[n] >= m:
            ocov["rst_kill"] += 1
            continue
        s = shd[m + pe]
        if s is None:
            assert expect is None, "cycle %d: source B lanes a shadow the reference does not know" % m
            x["l"], removed = 0, removed + 1
            continue
        ys = [lane(signed_acc(a), gm, gs, h, (x["res"] >> (16 * i)) & 0xFFFF, x["relu"])
              for i, (a, (gm, gs, h)) in enumerate(zip(s, unpack_par(x["par"])))]
        y, nsat = sum(b << (16 * i) for i, (b, _) in enumerate(ys)), sum(st for _, st in ys)
        if expect is not None:
            e = expect.get(m)
            assert e is not None, "cycle %d: laned, but source B has no value" % m
            assert e == (y, x["tag"], int(nsat > 0), list(s)), "cycle %d: source B %s != the reference %s" % (
                m, e, (y, x["tag"], int(nsat > 0), list(s)))
        laned[n] = (int(nsat > 0), x["tag"], y)
        ocov["sat_none" if nsat == 0 else "sat_one" if nsat == 1 else "sat_all" if nsat == 8 else "sat_some"] += 1
        ocov["relu_neg"] += x["relu"] and any(signed_acc(a) * gm < 0 for a, (gm, _, _) in zip(s, unpack_par(x["par"])))
        ocov["neg_y"] += any((y >> (16 * i + 15)) & 1 for i in range(8))
        ocov["ext1152"] += any(abs(signed_acc(a)) == EXTREME for a in s)
        tag1, tag0 = tag1 | x["tag"], tag0 | (~x["tag"] & 0xFFFF)
    assert expect is None or len(expect) == len(laned), "source B values for cycles the reference does not lane"
    ocov["tag_bits"] = bin(tag1 & tag0).count("1")
    head = "%d %d %d %d\n" % (lat, col_lat, lane_lat, ncyc)
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, "stim.txt"), "w") as fs, open(os.path.join(out, "exp.txt"), "w") as fe:
        fs.write(head)
        fe.write(head)
        for n, x in enumerate(cyc):
            ctl = (x["rst"] << 6 | x["v"] << 5 | x["f"] << 4 | x["c"] << 3 | x["s"] << 2 | x["l"] << 1 | x["relu"])
            win = "0" if x["win"] is None else "".join("%04x" % h for h in reversed(x["win"]))
            fs.write("%02x %x %x %s %x %x\n" % (ctl, x["tag"], sum(c << (8 * j) for j, c in enumerate(x["cd"])), win,
                                                x["par"], x["res"]))
            fe.write("1 %d %x %x\n" % laned[n] if n in laned else "0 0 0 0\n")
    return cov, ocov, len(laned), removed


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lat", type=int, required=True)
    ap.add_argument("--col-lat", type=int, required=True)
    ap.add_argument("--lane-lat", type=int, required=True)
    ap.add_argument("--n", type=int, default=6000)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    cyc = build(a.n, a.lat, random.Random(a.seed))
    cov, ocov, nl, removed = write(cyc, a.lat, a.col_lat, a.lane_lat, a.out)
    print("QF_CORE_GEN A cycles %d laned %d removed %d lat %d n %d seed %d %s" % (
        len(cyc), nl, removed, a.lat, a.n, a.seed, " ".join("%s %d" % kv for kv in list(cov.items()) + list(ocov.items()))))
    assert all(cov.values()) and all(ocov.values()) and ocov["tag_bits"] == 16, "a directed case is not covered"


if __name__ == "__main__":
    main()
