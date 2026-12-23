#!/usr/bin/env python3
"""Calibration check of the engine pipeline model (compile/i8rate.py Rate.pipeline) against the engine RTL: image intervals of a traced tb_eng run.

    CUDA_VISIBLE_DEVICES=0 python3 qc18bacc/hw/rd/tb/cal_eng.py RUN/best.pt LAYER NPE RATE_CACHE VECDIR:SIMLOG [VECDIR:SIMLOG ...]

VECDIR = export_eng.py output (idx.txt: the split images in run order), SIMLOG = the log of run_eng.sh with ENG_PLUSARGS=+trace (its ENG_LOG line; the
`PIX k start idle full lane_start lane_done input_words` lines).  Per run the RTL interval of image i = first pixel start of image i + 1 minus that of image i
(one image fewer than exported); the model interval is Rate.sequence_intervals on the same images in the same order.  Prints, per run and over all runs,
the mean RTL interval, the mean and the maximum |model / RTL - 1| per image.  Exit status 1 if the maximum error exceeds 2 %.
"""
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.abspath(os.path.join(HERE, "..", "..", "..", "..")))

from qc18bacc.compile import i8rate as I8  # noqa: E402
from qc18bacc.compile import program as P  # noqa: E402

TOL = 0.02


def rtl_intervals(simlog, npix):
    """image intervals [N - 1] of a traced run: the start cycle of the first pixel of image i + 1 minus that of image i."""
    start = [int(l.split()[2]) for l in open(simlog) if l.startswith("PIX ")]
    return np.array([start[i + npix] - start[i] for i in range(0, len(start) - npix, npix)])


def main():
    ckpt, layer, npe, cache, runs = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4], sys.argv[5:]
    prog, _, val = P.build_program(ckpt, split="test")
    p = next(q for q in prog.passes if q.name == layer)
    rate = I8.measure(prog, val, len(val[0]), cache=cache)
    worst, tot = 0.0, 0
    for run in runs:
        vec, log = run.split(":")
        idx = [int(v) for v in open(os.path.join(vec, "idx.txt")).read().split()]
        rtl = rtl_intervals(log, p.Hout * p.Wout)
        model = rate.sequence_intervals(p, npe, idx).numpy()
        err = np.abs(model / rtl - 1)
        print(f"{layer} {npe} PEs, {os.path.basename(vec.rstrip('/'))}: {len(rtl)} intervals, RTL mean {rtl.mean():.0f} (min {rtl.min()} max {rtl.max()}), "
              f"model mean {model.mean():.0f}, |error| mean {100 * err.mean():.2f} % max {100 * err.max():.2f} %")
        worst, tot = max(worst, err.max()), tot + len(rtl)
    print(f"{layer} {npe} PEs: {tot} images, max |model / RTL - 1| {100 * worst:.2f} % (limit {100 * TOL:.0f} %): {'PASS' if worst <= TOL else 'FAIL'}")
    return 0 if worst <= TOL else 1


if __name__ == "__main__":
    sys.exit(main())
