"""Program image: golden network -> 20 layer descriptors + the host-write list of everything but the image; the image
writes of one image.

Passes in the golden's order (fp16acc.net.passes = the hardware order).  Per pass: G = Cin_pad / 8 chunks, R = Cout / 8
block rows, input H = W from the map sizes (image 32; a pass writes H >> stride2), weight words at wbase + r * G + g
(cumulative), parameter words at pbase + r (cumulative).  The weight word of (r, g) holds the golden's block code of
(r, tap j * G + g) in slot j (fp16acc.conv: GEMM columns ordered (tap, group); a 1x1 conv already has its code at the
centre tap).  Asserted: every field width (layout), gs 0..40, every map fits 256 words, src != dst, a residual pass
reads its residual from a map other than its source and is never stride 2, the residual map has the output size,
and the total counts (21 768 weight, 600 parameter, 6 400 FC words for this network).
A descriptor without residual has res = 0 (don't care); the src != res invariant is asserted where res_en = 1.
"""
from dataclasses import dataclass

from fp16acc import conv
from fp16acc.net import CIN_PAD_IMG

from . import faults
from .layout import (FCB, FCW, HEAD_G, HEAD_HW, IMG, LAYER, MAPS, NCLS, NCOL, NCH, NWORD, PAR, PAR_ENTRY,
                     PAR_SLICES, WGT, Desc, host, pack_codes, pack_desc, pack_par, pack_pixel)

IMG_HW = 32
COUNTS = dict(layer=20, wgt=21768, par=600, fcw=HEAD_G * NCLS)
TRANSPOSE = [3 * kw + kh for kh, kw in conv.TAPS]


@dataclass
class Program:
    descs: list      # Desc per pass
    writes: list     # host writes (sel, addr, data) of everything but the image, in load order
    names: list      # golden pass name per descriptor


def descriptors(golden):
    size = {"R": IMG_HW}
    descs, wbase, pbase = [], 0, 0
    for i, p in enumerate(golden.passes):
        R, cols = p.codes.shape
        G = cols // 9
        H = size[p.src]
        s = p.stride == 2
        assert p.stride in (1, 2) and H in (4, 8, 16, 32) and H % (1 + s) == 0
        size[p.dst] = H >> s
        assert G * H <= NWORD and R * size[p.dst] <= NWORD, f"{p.name}: map exceeds {NWORD} words"
        assert p.src != p.dst, f"{p.name}: src == dst"
        if p.res:
            assert p.res != p.src and not s and size[p.res] == size[p.dst], f"{p.name}: residual invariant"
        descs.append(Desc(wbase=wbase, pbase=pbase, G=G, R=R, hl=H.bit_length() - 3, stride2=int(s),
                          src=MAPS[p.src], dst=MAPS[p.dst], res=MAPS[p.res] if p.res else 0, res_en=int(bool(p.res)),
                          relu=int(p.relu), last=int(i == len(golden.passes) - 1)))
        wbase += R * G
        pbase += R
    assert descs[-1].dst == MAPS["X"] and size["X"] == HEAD_HW and descs[-1].R == HEAD_G
    return descs


def weight_writes(p, d):
    tap = TRANSPOSE if faults.on("tap_transpose") else range(9)
    return [host(WGT, d.wbase + r * d.G + g, pack_codes([p.codes[r, tap[j] * d.G + g] for j in range(9)]))
            for r in range(d.R) for g in range(d.G)]


def param_writes(lane, d):
    gm, gs, h = (t.flatten().tolist() for t in (lane.gm, lane.gs, lane.h))
    assert len(gm) == d.R * NCH
    out = []
    for r in range(d.R):
        e = [pack_par(gm[8 * r + i], gs[8 * r + i], h[8 * r + i]) for i in range(NCH)]
        for s in range(PAR_SLICES):
            out.append(host(PAR, (d.pbase + r) << 2 | s, e[2 * s] | e[2 * s + 1] << PAR_ENTRY))
    return out


def fc_writes(golden):
    w8, b = golden.w8.tolist(), golden.b.tolist()
    assert len(w8) == NCLS and len(w8[0]) == HEAD_G * NCH
    out = [host(FCW, g << 7 | k, sum((w8[k][8 * g + i] & 0xFF) << 8 * i for i in range(NCH)))
           for g in range(HEAD_G) for k in range(NCLS)]
    assert all(-127 <= v <= 127 for row in w8 for v in row)
    return out + [host(FCB, k, b[k] & ((1 << 48) - 1)) for k in range(NCLS)]


def build(golden):
    descs = descriptors(golden)
    writes = [host(LAYER, i, pack_desc(d)) for i, d in enumerate(descs)]
    for p, d in zip(golden.passes, descs):
        writes += weight_writes(p, d)
    for p, d in zip(golden.passes, descs):
        writes += param_writes(golden.lanes[p.name], d)
    writes += fc_writes(golden)
    n = {k: sum(w[0] == sel for w in writes) for k, sel in (("layer", LAYER), ("wgt", WGT), ("par", PAR), ("fcw", FCW))}
    n["par"] //= PAR_SLICES
    assert n == COUNTS, f"program counts {n} != {COUNTS}"
    return Program(descs, writes, [p.name for p in golden.passes])


def image_writes(img):
    """img [8, 32, 32] binary16 patterns (one image of fp16acc.net.image) -> the 1 024 sel-5 writes, raster order."""
    assert tuple(img.shape) == (CIN_PAD_IMG, IMG_HW, NCOL)
    v = img.tolist()
    return [host(IMG, y << 5 | x, pack_pixel([v[c][y][x] for c in range(NCH)]))
            for y in range(IMG_HW) for x in range(NCOL)]
