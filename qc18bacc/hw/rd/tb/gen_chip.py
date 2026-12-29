#!/usr/bin/env python3
"""Configuration and whole-network vectors of the chip rd_chip (hw/rd/rtl) and its bench tb_chip (run_chip.sh), from a checkpoint.

    CUDA_VISIBLE_DEVICES=0 python3 qc18bacc/hw/rd/tb/gen_chip.py RUN/best.pt OUTDIR [--images 64] [--split test] [--depths FILE] [--fault code]
        [--rate-cache FILE]

PE counts = rdpipe's at T 3,628 (export_lpe.layer_split; block 6 from the measured i8rate of the whole split, --rate-cache), engine generics and program
images from the per-layer exporters (export_bin.engine / hm_engine, export_eng.engine), golden streams from dataflow.do_pass on the images (the first
--images of the split, in file order, back to back), nothing re-derived.  Files in OUTDIR:
  rd_cfg.sv   package rd_cfg: engine ids, engine records (rd_pkg types), stem constants, link FIFO depths
  pg.mem      chip program stream (rd_pgd: per engine a header {id, n} then its n beats); px.mem the pixel stream ({ch2, ch1, ch0}, raster order)
  taps.txt    "name words width" of every tapped stream; t_<name>.mem its golden words (stem_y<g>, stem_ob, <pass>_ob, <pass>_or<pe>, b6sc_or, b6c2_or, lo)
  lo.mem      golden logit words {last, class, int32 logit} (rd_cls); fscale.mem the per-class fp64 scale (bits); cls.txt golden class and label per image
  meta.txt    "images n_pg n_px"
--depths FILE: "link depth" lines (from a sizing run of the bench) replace the default depth of those links.  --fault code: one weight of b3.c1 corrupted in
the program stream only (two PE codes of PE 0, row 0 swapped); the golden words stay, the bench must FAIL.
"""
import argparse
import os
import sys

import numpy as np
import torch

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.abspath(os.path.join(HERE, "..", "..", "..", "..")))

import export_bin as EB  # noqa: E402
import export_eng as EE  # noqa: E402
import export_lpe as E  # noqa: E402
from qc18bacc.compile import dataflow as D  # noqa: E402
from qc18bacc.compile import i8rate as I8  # noqa: E402
from qc18bacc.compile import program as P  # noqa: E402

ENGINES = ["b0.c1", "b0.c2", "b1.c1", "b1.c2", "b2.c1", "b2.sc", "b2.c2", "b3.c1", "b3.c2", "b4.c1", "b4.sc", "b4.c2", "b5.c1", "b5.c2",
           "b6.hm", "b6.c1", "b6.sc", "b6.c2", "b7.c1", "b7.c2", "cls"]          # program port order of rd_pgd (rd_cfg E_*)
# inter-layer links (rd_chip): window links w_<consumer> and regroup links r_<consumer>; default depths before a sizing run
DEPTH_DEFAULT = 1024
WLINKS = ["b0c1", "b0c2", "b1c1", "b1c2", "b2c1", "b2c2", "b3c1", "b3c2", "b4c1", "b4c2", "b5c1", "b5c2", "b6c1", "b6c2", "b7c1", "b7c2"]
RLINKS = ["b0c2", "b1c2", "b2c2", "b3c2", "b4c2", "b5c2", "hm", "b6c2", "b7c2", "cls"]
FAULT_PASS = "b3.c1"


def sv(name):
    return name.replace(".", "").upper()


def hexlit(v, nbits):
    return f"{nbits}'h{v & ((1 << nbits) - 1):0{(nbits + 3) // 4}x}"


def packed(vals, w):
    return sum((int(v) & ((1 << w) - 1)) << (w * i) for i, v in enumerate(vals))


def stem_consts(prog, Ws):
    """rd_stem parameters: LUT, ternary weight masks (bit (c 9 + tap) 3 + ch), lane rows per channel."""
    st = prog.passes[0]
    assert st.kind == "stem" and st.k == 3 and st.stride == 1 and st.cout == 64
    w = (Ws[st.name].pos - Ws[st.name].neg)[0].view(9, P.CH, st.cout)[:, :3].cpu().numpy().astype(np.int64)    # [tap, ch, c]; image channels 3.. are 0
    wp = sum(1 << ((c * 9 + t) * 3 + ch) for c in range(64) for t in range(9) for ch in range(3) if w[t, ch, c] == 1)
    wn = sum(1 << ((c * 9 + t) * 3 + ch) for c in range(64) for t in range(9) for ch in range(3) if w[t, ch, c] == -1)
    col = lambda k: torch.as_tensor(st.p[k]).long().expand(64).cpu().tolist()
    bias, m, sel, T = col("bias"), col("m"), col("sel"), col("T")
    sgn = [int(v < 0) for v in torch.as_tensor(st.sgn).tolist()]
    assert all(-2 ** 15 <= v < 2 ** 15 for v in bias + T) and all(0 <= v < 2 ** 28 for v in m) and all(0 <= v < 16 for v in sel), "stem lane row outside rq_lane"
    lut = prog.lut.cpu().numpy().astype(np.int64)
    return dict(LUT=(packed(lut.ravel(), 8), 6144), WP=(wp, 64 * 27), WN=(wn, 64 * 27), SGN=(packed(sgn, 1), 64), BIAS=(packed(bias, 16), 1024),
                M=(packed(m, 28), 64 * 28), SEL=(packed(sel, 4), 256), T=(packed(T, 16), 1024))


def cls_image(prog):
    """rd_cls program: pool m0, pool sh - 1, NCLS x NM weight rows of 32 bytes (8 beats each), NCLS biases."""
    h = prog.head
    W8 = h["fW8"].cpu().numpy().astype(np.int64)
    ncls, nc = W8.shape
    m0, sh = int(h["pool_m0"].reshape(-1)[0]), int(h["pool_sh"].reshape(-1)[0])
    fbq = h["fbq"].cpu().numpy().astype(np.int64)
    assert 0 <= m0 < 2 ** 31 and 1 <= sh < 64 and all(-2 ** 31 <= v < 2 ** 31 for v in fbq)
    img = [m0, sh - 1]
    for j in range(ncls):
        for k in range(nc // 32):
            row = packed(W8[j, 32 * k:32 * k + 32], 8)
            img += [(row >> (32 * b)) & 0xFFFFFFFF for b in range(8)]
    return img + [int(v) & 0xFFFFFFFF for v in fbq]


def fault_code(img):
    """corrupt weights of PE 0, code row 0 in an eng_bin program image (ENGCFG 2 beats, PECFG header + 2 beats, then the first CODE record): byte 0's
    10-b PE code is swapped with the first byte of the row whose code differs (two legal codes of different coefficient states; a single flipped code bit
    can be a don't-care of the decoded state)."""
    i, nb = 5, -(-10 * P.KB // 32)
    assert img[i] >> 28 == EE.T_CODE and (img[i] >> 20) & 0xFF == 0 and img[i] & 0xFFFFF == 0, "first CODE record not where expected"
    row = sum(img[i + 1 + k] << (32 * k) for k in range(nb))
    f = [(row >> (10 * j)) & 0x3FF for j in range(P.KB)]
    j = next(j for j in range(1, P.KB) if f[j] != f[0])
    f[0], f[j] = f[j], f[0]
    row = sum(v << (10 * k) for k, v in enumerate(f))
    img = list(img)
    img[i + 1:i + 1 + nb] = [(row >> (32 * k)) & 0xFFFFFFFF for k in range(nb)]
    return img


def rec(ps, pn):
    return hexlit(packed(ps, 8), 512), hexlit(packed(pn, 8), 512)


@torch.no_grad()
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("out")
    ap.add_argument("--images", type=int, default=64)
    P.add_split_arg(ap, "test")
    ap.add_argument("--depths", help="file of 'link depth' lines from a sizing run")
    ap.add_argument("--fault", choices=("code",))
    ap.add_argument("--rate-cache", help="i8rate.measure cache of the whole split (written when missing)")
    a = ap.parse_args()
    dev = "cuda"
    prog, _, val = P.build_program(a.ckpt, split=a.split)
    byname = {p.name: p for p in prog.passes}
    Ws = {q.name: D.PEWeights(q, dev) for q in prog.passes if q.k}
    rate = I8.measure(prog, val, len(val[0]), cache=a.rate_cache)
    os.makedirs(a.out, exist_ok=True)
    w = lambda name, lines: open(os.path.join(a.out, name), "w").write("\n".join(lines) + "\n")

    # ---- engines: generics, program images
    cfg, imgs, info = [], {}, {}
    for name in ENGINES:
        if name == "cls":
            imgs[name] = cls_image(prog)
            continue
        p = byname[name]
        if p.kind == "hm":
            g, imgs[name] = EB.hm_engine(p)
            cfg.append(f"    localparam hm_t {sv(name)} = '{{ng: {g['NG']}, nl: {g['NL']}, dh: {g['DH']}}};")
        elif p.inb == 8:
            _, n, _ = E.layer_split(p, rate=rate)
            g, imgs[name] = EE.engine(p, Ws[name], n)
            cfg.append(f"    localparam i8_t {sv(name)} = '{{" + ", ".join(f"{k.lower()}: {v}" for k, v in g.items()) + "};")
        else:
            g, img, inf, _ = EB.engine(p, Ws[name])
            imgs[name] = fault_code(img) if (a.fault == "code" and name == FAULT_PASS) else img
            info[name] = inf
            ps, pn = rec([i[0] for i in inf], [i[1] for i in inf])
            cfg.append(f"    localparam bin_t {sv(name)} = '{{" + ", ".join(f"{k.lower()}: {v}" for k, v in g.items()) + f", ps: {ps}, pn: {pn}}};")
        print(f"CHIP_ENGINE {name}: " + " ".join(f"{k}={v}" for k, v in g.items()) + f", program beats {len(imgs[name])}")
    pg = []
    for e, name in enumerate(ENGINES):
        pg += [(e << 24) | len(imgs[name])] + imgs[name]

    # ---- golden streams over the images, back to back
    idx = list(range(a.images))
    x = val[0][idx]
    N = len(idx)
    bf = D.Bufs(N, dev)
    D.load_image(prog, bf, x, dev)
    taps = {}
    for p in prog.passes:
        D.do_pass(prog, p, bf, Ws, dev, {})
        L, n = p.Hout * p.Wout, sv(p.name).lower()
        if p.kind == "stem":
            for gi, ws in enumerate(EB.pe_words(bf.read("S", L, p.cout), [(gg, 1) for gg in range(p.cout // 8)])):
                taps[f"stem_y{gi}"] = (ws, 136)
            taps["stem_ob"] = (EE.plane_words(bf.read("B1", L, p.cout)[:, None]), 32)
        elif p.kind == "hm":
            taps["b6hm_ob"] = (EB.hm_ob_words(p, bf), 64)
        elif p.inb == 8:
            ob, orr = EE.out_words(p, bf)
            if ob:
                taps[f"{n}_ob"] = (ob, 64 if p.kind == "wc1" else 32)
            if orr:
                taps[f"{n}_or"] = (orr, 152)
        else:
            ob = EB.ob_words(p, bf)
            if ob:
                taps[f"{n}_ob"] = (ob, 32)
            if EB.kinds(p)[1]:
                for pi, ws in enumerate(EB.pe_words(bf.read("S", L, p.cout), info[p.name])):
                    taps[f"{n}_or{pi}"] = (ws, 136)
    lgi = D.head_int(prog, bf, dev).cpu().numpy().astype(np.int64)                  # [N, NCLS]
    lgf = D.head(prog, bf, dev)
    ref, _ = D.run(prog, x, dev, Ws)
    assert torch.equal(lgf, ref), "head_int x fscale != dataflow logits"
    ncls = lgi.shape[1]
    taps["lo"] = ([f"{((j == ncls - 1) << 39) | (j << 32) | (int(lgi[i, j]) & 0xFFFFFFFF):010x}" for i in range(N) for j in range(ncls)], 40)
    for k, (ws, wd) in taps.items():
        w(f"t_{k}.mem", ws or ["0"])
    w("taps.txt", [f"{k} {len(ws)} {wd}" for k, (ws, wd) in taps.items()])
    cls = lgf.argmax(1).cpu().tolist()
    w("cls.txt", [f"{c} {int(y)}" for c, y in zip(cls, val[1][idx].cpu().tolist())])
    w("fscale.mem", [f"{np.float64(v).view(np.uint64):016x}" for v in prog.head["fscale"].cpu().numpy()])

    # ---- pixels, program, package
    px = x.cpu().numpy().astype(np.int64)                                              # [N, 32, 32, 3]
    pxw = [f"{px[i, r, c, 0] | px[i, r, c, 1] << 8 | px[i, r, c, 2] << 16:06x}" for i in range(N) for r in range(32) for c in range(32)]
    w("px.mem", pxw)
    w("pg.mem", [f"{v:08x}" for v in pg])
    w("meta.txt", [f"{N} {len(pg)} {len(pxw)}"])
    dep = {f"w_{k}": DEPTH_DEFAULT for k in WLINKS} | {f"r_{k}": DEPTH_DEFAULT for k in RLINKS}
    if a.depths:
        for line in open(a.depths):
            k, d = line.split()
            assert k in dep, f"unknown link {k}"
            dep[k] = int(d)
    sc = stem_consts(prog, Ws)
    pkg = ["// rd_cfg: generated by qc18bacc/hw/rd/tb/gen_chip.py from " + os.path.basename(os.path.dirname(os.path.abspath(a.ckpt))) + " (do not edit)",
           "package rd_cfg;", "    import rd_pkg::*;", f"    localparam int NE = {len(ENGINES)};"]
    pkg += [f"    localparam int E_{sv(nm)} = {e};" for e, nm in enumerate(ENGINES)]
    pkg += cfg
    pkg += [f"    localparam logic [{nb - 1}:0] STEM_{k} = {hexlit(v, nb)};" for k, (v, nb) in sc.items()]
    pkg += [f"    localparam int D_{k.upper()} = {d};" for k, d in dep.items()]
    pkg += ["endpackage"]
    w("rd_cfg.sv", pkg)
    print(f"CHIP_GEN images {N} program beats {len(pg)} pixels {len(pxw)} taps {len(taps)}{' fault ' + a.fault if a.fault else ''}; golden accuracy "
          f"{sum(int(c == y) for c, y in zip(cls, val[1][idx].cpu().tolist()))} / {N}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
