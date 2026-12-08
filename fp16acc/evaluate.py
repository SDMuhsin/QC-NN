"""VAL top-1 of the golden model and of the float model (CPU):

    python3 -m fp16acc.evaluate CKPT [--n N] [--bs 250]

Golden: host image conversion (net.image) -> integer logits -> host class argmax(logit * fsw).  Float model: the
checkpoint's torch model in float32 eval mode on the unrounded normalised image.  Prints both top-1, the number of
images whose classes differ, the saturation / E = 31 counts of the golden, and the golden's seconds per 1000 images.
evaluate() is shared with the TEST-set command (fp16acc.testset).
"""
import argparse
import time

import torch

from qc18b import data

from .net import Golden, image


@torch.no_grad()
def evaluate(golden, x, y, bs):
    hit_g = hit_f = diff = 0
    counts = dict(sat=0, e31=0)
    tg = 0.0
    for i in range(0, len(x), bs):
        xb, yb = x[i:i + bs], y[i:i + bs]
        t = time.time()
        logit, c = golden.forward(image(xb))
        cg = golden.classify(logit)
        tg += time.time() - t
        cf = golden.model(data.prep(xb)).argmax(1)
        hit_g += int((cg == yb).sum())
        hit_f += int((cf == yb).sum())
        diff += int((cg != cf).sum())
        counts = {k: counts[k] + c[k] for k in counts}
    return dict(n=len(x), golden=100 * hit_g / len(x), float=100 * hit_f / len(x), diff=diff,
                sec_per_1000=1000 * tg / len(x), **counts)


def report(name, r):
    print(f"{name}: {r['n']} images  top-1 golden {r['golden']:.2f} %  float {r['float']:.2f} %  "
          f"argmax differs on {r['diff']}  saturations {r['sat']}  E=31 patterns {r['e31']}  "
          f"golden {r['sec_per_1000']:.1f} s / 1000 images")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("--n", type=int, default=0, help="first N VAL images (0 = all)")
    ap.add_argument("--bs", type=int, default=250)
    a = ap.parse_args()
    golden = Golden(a.ckpt)
    _, (x, y) = data.split("cpu")
    n = a.n or len(x)
    report("VAL", evaluate(golden, x[:n], y[:n], a.bs))


if __name__ == "__main__":
    main()
