#!/usr/bin/env python3
"""Source B of tb_qf_col.sv: groups of real layers fed to the column as the chip feeds them, expected values from the
golden network (fp16acc.net.Golden, trace[pass]["acc"]).  torch, CPU, local only; VALIDATION images only.

    python3 -I fp16acc/hw/tb/gen_col_net.py --ckpt CKPT --rows 16 --kb 9 --accw ACC_W --lat LAT [--seed 1] --out DIR

A group (pass, input row y, tile t, block row r, image) is G = Cin_pad / 8 cycles, one per input channel group g:
cd = the 9 codes of (pass, r, g) (GEMM column tap * G + g), window = rows y-1 .. y+1, map columns 16 t - 1 .. 16 t + 16
of group g of the pass's input map (+0 outside the map); first at g = 0; the drain (capture + 15 shifts) rides on the
next group (gen_col.groups).  Drained pixel p <-> map column 16 t + p, lane i <-> output channel 8 r + i.  Stride-2
passes (3x3 and the 1x1 shortcuts) run the same stride-1 wiring at input resolution on even rows: only even pixels have
a golden value (output row y / 2, column (16 t + p) / 2); pixels beyond the map width are not compared.  The vectors
(gen_col.write) carry the golden values only, each asserted equal to the source-A reference on the same stream.
Groups: PLAN below (stem, W = 32 / 16 / 8 / 4 passes, stride-2 3x3, 1x1 shortcuts; top / bottom / random rows, both tiles
at W = 32, every block row of blocks.0.c1 and blocks.7.c2 at one position), images = 2 seeded VALIDATION indices.
"""
import argparse
import os
import random
import sys
from collections import Counter

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..")))
import torch  # noqa: E402

from fp16acc.hw.tb.gen_col import ColStim, groups, write  # noqa: E402
from fp16acc.net import Golden, image  # noqa: E402
from qc18b import data  # noqa: E402

# (pass, random middle rows, rows 0 and last too, block rows per position (0: all))
PLAN = (
    ("stem",        3, True, 4),
    ("blocks.0.c1", 3, True, 4),
    ("blocks.0.c1", 1, False, 0),
    ("blocks.2.c1", 3, True, 4),     # stride 2, 3x3, W = 32
    ("blocks.2.sc", 3, True, 4),     # stride 2, 1x1 shortcut, W = 32
    ("blocks.2.c2", 2, True, 4),     # W = 16
    ("blocks.4.sc", 2, True, 4),     # stride 2, 1x1 shortcut, W = 16
    ("blocks.5.c1", 3, True, 8),     # W = 8, 32 groups
    ("blocks.7.c2", 1, False, 0),    # W = 4, 64 groups, all 64 block rows
    ("blocks.7.c2", 0, True, 4),
)


def plan(rng, passes, h_in, rows):
    """[(pass, y, t, r, image)] of PLAN; stride-2 rows even."""
    out = []
    for name, nmid, edges, nr in PLAN:
        p, h = passes[name], h_in[name]
        st = p.stride
        ys = list(range(0, h, st))
        pick = ([ys[0], ys[-1]] if edges else []) + rng.sample(ys[1:-1], nmid)
        nrow = p.codes.shape[0]
        for y in pick:
            for t in range((h + rows - 1) // rows):
                for r in (range(nrow) if nr == 0 else sorted(rng.sample(range(nrow), nr))):
                    out.append((name, y, t, r, rng.randrange(2)))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ckpt", required=True)
    ap.add_argument("--rows", type=int, required=True)
    ap.add_argument("--kb", type=int, required=True)
    ap.add_argument("--accw", type=int, required=True)
    ap.add_argument("--lat", type=int, required=True)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    assert a.rows == 16 and a.kb == 9, "the chip's tile is 16 pixels of a 3x3 window"
    rng = random.Random(a.seed)
    torch.set_grad_enabled(False)
    golden = Golden(a.ckpt)
    _, (xv, _) = data.split("cpu")                      # VALIDATION split only
    idx = rng.sample(range(len(xv)), 2)
    trace = {}
    golden.forward(image(xv[idx]), trace=trace)
    maps, src = {"R": trace["img"]}, {}
    for p in golden.passes:                             # the input map of every pass (hardware pass order)
        src[p.name] = maps[p.src]
        maps[p.dst] = trace[p.name]["y"]
    passes = {p.name: p for p in golden.passes}
    h_in = {n: m.shape[2] for n, m in src.items()}

    st = ColStim(9, a.rows, rng)
    for _ in range(3):
        st.add(rst=0)
    grp, want = [], []
    for name, y, t, r, im in plan(rng, passes, h_in, a.rows):
        p, m = passes[name], src[name]
        ng, h, w = m.shape[1] // 8, m.shape[2], m.shape[3]
        assert p.codes.shape[1] == 9 * ng and m.shape[2] == m.shape[3]
        px = lambda c, yy, xx: int(m[im, c, yy, xx]) if 0 <= yy < h and 0 <= xx < w else 0
        cyc = []
        for g in range(ng):
            win = [px(8 * g + n, y - 1 + wr, a.rows * t - 1 + wc)
                   for wr in range(3) for wc in range(a.rows + 2) for n in range(8)]
            cyc.append((win, [int(p.codes[r, j * ng + g]) for j in range(9)]))
        grp.append(cyc)
        acc = trace[name]["acc"]
        pix = {}
        for k in range(a.rows):
            x = a.rows * t + k
            if x < w and x % p.stride == 0:
                pix[k] = [int(acc[im, 8 * r + i, y // p.stride, x // p.stride]) for i in range(8)]
        want.append((name, pix))
    caps = groups(st, grp)
    for _ in range(a.lat + 1):
        st.add()
    expect = {caps[i] + a.lat + k: v for i, (_, pix) in enumerate(want) for k, v in pix.items()}
    cov, ndef = write(st.cyc, a.rows, a.kb, a.accw, a.lat, a.out, expect)
    assert ndef == len(expect) > 0
    per = Counter(n for n, _ in want)
    print("QF_COL_GEN B cycles %d groups %d compared pixels %d lat %d images %s groups per pass: %s" % (
        len(st.cyc), len(want), ndef, a.lat, idx, " ".join("%s %d" % kv for kv in per.items())))


if __name__ == "__main__":
    main()
