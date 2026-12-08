"""TEST-set top-1 of the golden and the float model, run exactly once, at sign-off, by the reviewer:

    python3 -m fp16acc.testset CKPT

Same measurement as fp16acc.evaluate on the 10 000 CIFAR-100 test images.
"""
import argparse

from qc18b import data

from .evaluate import evaluate, report
from .net import Golden


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("--bs", type=int, default=250)
    a = ap.parse_args()
    golden = Golden(a.ckpt)
    x, y = data.test("cpu")
    report("TEST", evaluate(golden, x, y, a.bs))


if __name__ == "__main__":
    main()
