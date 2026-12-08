"""Test suite of the golden model (VAL images only, CPU):

    python3 -m fp16acc.selftest CKPT [--random 1000000] [--n-acc 4] [--n-layer 2] [--n-sat 1000]

Groups: a / b primitives (selftest_arith), c - f network (selftest_net).  One PASS / FAIL line per test, a final
count; exit status 1 on any failure.  The expand(decode(encode(codes))) == conv matrix check of every conv runs
when the golden is built (net.passes) and is reported as e_codes_matrix.
"""
import argparse
import sys
import time

from qc18b import data

from . import net, selftest_arith, selftest_net


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("--random", type=int, default=1_000_000, help="random cases of a_lane_random and b_rne_numpy")
    ap.add_argument("--n-acc", type=int, default=4, help="VAL images of the accumulator test (c)")
    ap.add_argument("--n-layer", type=int, default=2, help="VAL images of the per-layer float64 test (d)")
    ap.add_argument("--n-sat", type=int, default=1000, help="VAL images of the saturation / E=31 count (f)")
    a = ap.parse_args()
    t0 = time.time()
    golden = net.Golden(a.ckpt)
    _, (xv, _) = data.split("cpu")
    ctx = selftest_net.Ctx(golden, net.image(xv[:max(a.n_acc, a.n_layer, a.n_sat, 1)]))
    tests = selftest_arith.tests(a.random)
    tests.append(("e_codes_matrix", lambda: (True, f"expand(decode(encode(codes))) == conv.matrix() for "
                                                   f"{len(golden.passes)} convs (asserted at build)")))
    tests += selftest_net.tests(ctx, a.n_acc, a.n_layer, a.n_sat)
    fails = 0
    for name, fn in tests:
        t = time.time()
        try:
            ok, msg = fn()
        except Exception as e:                                   # a crashing test is a failing test
            ok, msg = False, f"{type(e).__name__}: {e}"
        fails += not ok
        print(f"{'PASS' if ok else 'FAIL'} {name}: {msg} [{time.time() - t:.1f} s]", flush=True)
    print(f"{len(tests) - fails} passed, {fails} failed ({time.time() - t0:.0f} s)")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
