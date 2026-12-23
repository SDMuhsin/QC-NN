#!/usr/bin/env python3
"""Cycles per pixel of the int8 leaf PE (lpe_i8) on real block-6 data, against the rdpipe model.

    CUDA_VISIBLE_DEVICES=0 python3 qc18bacc/hw/rd/tb/rate_i8.py RUN/best.pt [--images 64]

Per (image, pixel, chunk) the plane mask = the planes whose 288-b patch is not all zero (what lpe_i8_seq skips); a code row of that chunk takes
max(1, popcount(mask)) cycles (an empty chunk still takes one dummy cycle).  PE p runs its ROWS rows (rdpipe's n PEs, work split of export_lpe),
so it needs cycles[p] = sum of its rows; the engine starts all PEs of a layer together, so a pixel takes max over p (lockstep, what
lpe_i8_chain implements; no stall for the lead-out wait counted).  Compared with rdpipe: planes per word (PLANES), cycles per image
npix x ceil(U / n) x planes + OVH x Hout, and with the plane count of the golden's tile skip (dataflow.pe_array items, one 16-pixel tile).
"""
import argparse
import sys

import numpy as np
import torch

import export_lpe as E
import export_lpe_i8 as X
from qc18bacc.compile import dataflow as D, program as P, rdpipe as RP


@torch.no_grad()
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("--images", type=int, default=64)
    ap.add_argument("--batch", type=int, default=16)
    a = ap.parse_args()
    dev = "cuda"
    prog, _, val = P.build_program(a.ckpt)
    Ws = {q.name: D.PEWeights(q, dev) for q in prog.passes if q.k}
    print("layer  n  rows  pixels  planes/word(pixel mask)  planes/word(golden tile)  rdpipe planes | cycles/image: lockstep max-PE  mean-PE  "
          "rdpipe  ratio  | worst image  mean cycles/pixel (lockstep)")
    for p in X.i8_passes(prog):
        U, n, blk = E.layer_split(p)
        nch, L = p.nchunk, p.Hout * p.Wout
        cyc_l, cyc_m, pl_px, pl_tile, hist = [], [], [], [], torch.zeros(9, dtype=torch.long)
        for i0 in range(0, a.images, a.batch):
            k = min(a.batch, a.images - i0)
            bf = D.Bufs(k, dev)
            D.load_image(prog, bf, val[0][i0:i0 + k], dev)
            for q in prog.passes:
                if q is p:
                    break
                D.do_pass(prog, q, bf, Ws, dev, {})
            Li = p.Hin * p.Win
            planes = [(D.nchw(bf.read(p.src, Li, p.cin, plane=b), p.Hin, p.Win).float(), b == 7) for b in range(8)]
            mask = torch.stack([D.patches(m, p).any(-1) for m, _ in planes], -1)       # [k, L, nch, 8]
            row = mask.sum(-1).clamp(min=1)                                             # cycles of a code row of that chunk
            per_pe = torch.stack([row[:, :, [(r0 + j) % nch for j in range(r1 - r0)]].sum(-1) for r0, r1 in blk], -1)   # [k, L, n]
            cyc_l.append(per_pe.max(-1).values.sum(-1).cpu())                           # per image, lockstep
            cyc_m.append(per_pe.float().mean(-1).sum(-1).cpu())                         # per image, perfectly balanced PEs
            pl_px.append(mask.sum(-1).float().mean().item() * k)
            _, items = D.pe_array(p, planes, True, Ws[p.name])
            pl_tile.append(items.sum().item() / (items.shape[0] * items.shape[1] * nch))
            hist += torch.bincount(mask.sum(-1).flatten(), minlength=9).cpu()
        lk, mn = torch.cat(cyc_l), torch.cat(cyc_m)
        hs = " ".join(f"{100 * h / hist.sum():.0f}" for h in hist.tolist())
        lay = RP.Layer(p)
        model = lay.cycles(n, E.OVH)
        planes_px = sum(pl_px) / a.images
        print(f"{p.name:6s}{n:3d}{max(b - a_ for a_, b in blk):5d}{L:7d}{planes_px:18.3f}{np.mean(pl_tile):26.3f}{lay.planes:16.3f} |"
              f"{lk.float().mean():24.1f}{mn.mean():9.1f}{model:9.1f}{lk.float().mean() / model:7.3f} |{lk.max():8d}{lk.float().mean() / L:14.2f}  | % of (pixel, chunk) with 0..8 planes: {hs}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
