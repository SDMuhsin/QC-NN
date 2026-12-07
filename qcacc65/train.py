"""qc18b.train_bin with the consensus QC structure of qcacc65.consensus.  Own options (stripped before qc18b.train_bin
parses argv; everything else is the qc18b recipe, unchanged):
  --live hard|sticky       rule of the live blocks (hard = the qc18 forward); --delta D (sticky)
  --freeze FROM TO         progressive consensus freezing over the epochs FROM..TO (0-based; FROM = TO: one shot)
  --win W --tau TAU        duty window in epochs and consensus threshold of the freezing
    CUDA_VISIBLE_DEVICES=0 python3 -m qcacc65.train --freeze 100 180 <qc18b.train_bin options> --out DIR
"""
import argparse
import runpy
import sys

import qc18.train

from .consensus import Controller

if __name__ == "__main__":
    p = argparse.ArgumentParser(allow_abbrev=False)
    p.add_argument("--live", default="hard", choices=["hard", "sticky"])
    p.add_argument("--delta", type=float, default=0.0)
    p.add_argument("--freeze", type=int, nargs=2, default=[-1, -1])
    p.add_argument("--win", type=int, default=1)
    p.add_argument("--tau", type=float, default=0.5)
    x, rest = p.parse_known_args()
    sys.argv = sys.argv[:1] + rest
    ctl = Controller(x.live, x.delta, x.tau, x.freeze[0], x.freeze[1], x.win)

    class Snapper(qc18.train.Snapper):         # the trainer's per-step / per-epoch hook object
        def __init__(self, a, model):
            super().__init__(a, model)
            ctl.bind(model)
            print(f"consensus {vars(x)}", flush=True)

        def epoch_start(self, ep):
            super().epoch_start(ep)
            ctl.epoch_start(ep)

        def step(self, ep, i):
            super().step(ep, i)
            ctl.step()

    qc18.train.Snapper = Snapper
    runpy.run_module("qc18b.train_bin", run_name="__main__")
