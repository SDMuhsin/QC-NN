"""CIFAR-100 TEST accuracy of the integer golden IntBin2 (the network the FPGA reproduces bit-exactly), final report only:
    python3 -m qc18bacc.golden_p2_test RUN/best.pt [cuda|cpu]

The chip outputs integer logits L (one per class); the class is argmax(L x fscale[c]) with one fp scale per class, applied
by the host.  Prints that accuracy, the raw integer argmax accuracy (no host scale) and the val accuracy (= golden_p2).
The network and the exported vectors (hw/tb/export_top3.py) come from compile.program.load(golden="p2").
"""
import sys

import torch

from qc18b import data
from qc18bacc.compile import program as P


def main():
    ckpt, dev = sys.argv[1], (sys.argv[2] if len(sys.argv) > 2 else "cuda")
    torch.backends.cudnn.allow_tf32 = torch.backends.cuda.matmul.allow_tf32 = False
    with torch.no_grad():
        _, _, net, (xv, yv) = P.load(ckpt, dev, golden="p2")
        xs, ys = data.test(dev)
        net.sat = 0
        pf, pi = [], []
        for i in range(0, len(xs), 500):
            r = net(xs[i:i + 500])
            fs = net.fscale.double().to(r.device)
            L = torch.round(r / fs)
            assert torch.equal(L * fs, r), "golden logits are not integer x fscale"
            pf.append(r.argmax(1))
            pi.append(L.argmax(1))
        pf, pi = torch.cat(pf), torch.cat(pi)
        pv = torch.cat([net(xv[i:i + 500]).argmax(1) for i in range(0, len(xv), 500)])
        n = len(ys)
        print("IntBin2 test top1 (integer logits x fscale, argmax) %.2f %% (%d / %d)" % (100 * (pf == ys).double().mean(), int((pf == ys).sum()), n))
        print("IntBin2 test top1 (raw integer argmax, no host scale) %.2f %% (%d / %d), saturations %d"
              % (100 * (pi == ys).double().mean(), int((pi == ys).sum()), n, net.sat))
        print("IntBin2 val top1 %.2f %% (%d)" % (100 * (pv == yv).double().mean(), len(yv)))


if __name__ == "__main__":
    sys.exit(main())
