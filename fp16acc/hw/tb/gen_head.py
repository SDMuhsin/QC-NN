#!/usr/bin/env python3
"""Commands + expected logits for tb_qf_head.sv (CPU only; validation images only).

    python3 -I fp16acc/hw/tb/gen_head.py CKPT [--images 3] [--seed 1] --out DIR

Writes DIR/cmd.txt (format in tb_qf_head.sv): per case the map X into the bench's stand-in memory (word g * 4 + y,
column x, channel 8g + i at [16i +: 16]), the FC weights (addr {g, k}, W8[k][8g + i] at [8i+7 : 8i]) and biases
(addr k, B[k] 48-b two's complement), the 100 expected logits and a run command.  Cases:
  (a) golden: the final map X (trace "blocks.7.c2" y), W8 and B of fp16acc.net.Golden(CKPT) for the first --images
      validation images (qc18b.data.split; the test set is never loaded); expected logits = the trace's "logit"
      (cross-checked against fp16acc.arith.head of the same X).
  (b) synthetic, expected logits = fp16acc.arith.head: every pixel 0x7BFF with W8 = +127 / -127 / -128 and
      B = +/-(2^47 - 1) (largest |logit|), a per-class mix of those, E = 31 patterns (both signs), subnormals, all
      zeros, random signed words with random int8 weights and 48-b biases.
  (c) two starts back to back and starts while busy (run modes 2 and 1) on golden and synthetic cases.
Last, DIR/cfg.txt: the line "QF_HEAD_CFG ng 64 nk 100" (the groups / classes assumed here; the bench's +cfg line,
run_tb_head.sh runs a directory only if they are equal).
"""
import argparse
import os
import random
import sys

import torch

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..")))
from fp16acc import arith  # noqa: E402

BMAX = (1 << 47) - 1
NG, NK = 64, 100


def emit_case(f, x, w8, b, logit, mode, label):
    """x [512, 4, 4] binary16 patterns, w8 [100, 512], b [100], logit [100] (int64 tensors)."""
    x, w8 = x.tolist(), w8.tolist()
    for g in range(NG):
        for y in range(4):
            for col in range(4):
                d = sum(x[8 * g + i][y][col] << (16 * i) for i in range(8))
                f.write("X %x %x %032x\n" % (g * 4 + y, col, d))
    for g in range(NG):
        for k in range(NK):
            d = sum((w8[k][8 * g + i] & 0xFF) << (8 * i) for i in range(8))
            f.write("W %x %016x\n" % (g << 7 | k, d))
    for k, v in enumerate(b.tolist()):
        f.write("B %x %012x\n" % (k, v & ((1 << 48) - 1)))
    for k, v in enumerate(logit.tolist()):
        f.write("E %d %016x\n" % (k, v & ((1 << 64) - 1)))
    f.write("G %d %s\n" % (mode, label))


def synthetic(rng):
    """(label, x, w8, b) of the synthetic extremes."""
    full = lambda v: torch.full((512, 4, 4), v, dtype=torch.int64)  # noqa: E731
    cases = []
    for wv in (127, -127, -128):
        for bs in (1, -1):
            cases.append(("max_w%+d_b%+d" % (wv, bs), full(0x7BFF), torch.full((NK, 512), wv, dtype=torch.int64),
                          torch.full((NK,), bs * BMAX, dtype=torch.int64)))
    wmix = torch.tensor([[rng.choice((127, -127, -128))] * 512 for _ in range(NK)], dtype=torch.int64)
    bmix = torch.tensor([rng.choice((BMAX, -BMAX)) for _ in range(NK)], dtype=torch.int64)
    cases.append(("max_mix", full(0x7BFF), wmix, bmix))

    def rw():
        return torch.tensor([[rng.randrange(-128, 128) for _ in range(512)] for _ in range(NK)], dtype=torch.int64)

    def rb():
        return torch.tensor([rng.randrange(-BMAX, BMAX + 1) for _ in range(NK)], dtype=torch.int64)

    def rx(fn):
        return torch.tensor([fn() for _ in range(512 * 16)], dtype=torch.int64).view(512, 4, 4)

    cases.append(("e31", rx(lambda: 0x7C00 | rng.randrange(1024) | rng.randrange(2) << 15), rw(), rb()))
    cases.append(("subnormal", rx(lambda: rng.randrange(1024) | (rng.random() < 0.2) << 15), rw(), rb()))
    cases.append(("zero", rx(lambda: rng.choice((0, 0x8000))), rw(), rb()))
    cases.append(("random_signed", rx(lambda: rng.randrange(1 << 16)), rw(), rb()))
    return cases


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("--images", type=int, default=3)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    assert a.images >= 3
    from qc18b import data
    from fp16acc.net import Golden, image
    torch.set_num_threads(8)
    rng = random.Random(a.seed)
    os.makedirs(a.out, exist_ok=True)
    golden = Golden(a.ckpt)
    _, (xv, _) = data.split("cpu")
    n = 0
    with open(os.path.join(a.out, "cmd.txt"), "w") as f:
        with torch.no_grad():
            for i in range(a.images):
                tr = {}
                golden.forward(image(xv[i:i + 1]), trace=tr)
                x = torch.from_numpy(tr["blocks.7.c2"]["y"].astype("int64"))[0]
                logit = torch.from_numpy(tr["logit"])[0]
                assert torch.equal(arith.head(x[None], golden.w8, golden.b)[1][0], logit)
                emit_case(f, x, golden.w8, golden.b, logit, 2 if i == 0 else 1 if i == 1 else 0, "val%d" % i)
                n += 1
        for j, (label, x, w8, b) in enumerate(synthetic(rng)):
            logit = arith.head(x[None], w8, b)[1][0]
            emit_case(f, x, w8, b, logit, (1, 2, 0)[j % 3], label)
            n += 1
    with open(os.path.join(a.out, "cfg.txt"), "w") as f:
        f.write("QF_HEAD_CFG ng %d nk %d\n" % (NG, NK))
    print("QF_HEAD_GEN cases %d (val images %d) out %s" % (n, a.images, a.out))


if __name__ == "__main__":
    main()
