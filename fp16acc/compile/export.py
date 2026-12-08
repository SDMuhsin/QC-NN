"""Exporter of the chip bench vectors (CPU, VALIDATION images only):

    python3 -m fp16acc.compile.export CKPT OUT [--images I ...]      (default VAL images 60 0 61)

OUT/prog/prog.txt (host writes of everything but the image), prog/timeout.txt, prog/sched.txt (command stream, image
independent), prog/stats.txt (workload); OUT/img<I>/img.txt (1 024 image writes), logits.txt, writes.txt.  Formats:
fp16acc.compile.textio.  Everything is computed first; files are written only if, for every image, the machine
reproduced every golden map write, the map completeness, the logits and the class, the golden had no saturation and
no E = 31 pattern, and the images and their logits are pairwise distinct.  prog.txt / img.txt are then read back and
must give the same host-write lists.  OUT must lie outside the repository.
"""
import argparse
import os
import sys
import time

from fp16acc.net import Golden

from . import program, schedule, stats, textio
from .layout import WGT
from .verify import Mismatch, val_images, verify

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def outside_repo(out):
    o, r = os.path.realpath(out), os.path.realpath(REPO)
    return os.path.commonpath([o, r]) != r


def run_images(golden, prog, indices):
    imgs = val_images(indices)
    res = {}
    for i, img in zip(indices, imgs):
        r = verify(golden, prog.writes, img)
        if r["gsat"] or r["ge31"] or r["sat"]:
            raise Mismatch(f"image {i}: saturations golden {r['gsat']} machine {r['sat']}, E=31 {r['ge31']}")
        r["img"] = program.image_writes(img)
        res[i] = r
        print(f"image {i}: machine == golden: {len(r['writes'])} writes, 100 logits, class {r['cls']} "
              f"[{r['seconds']:.1f} s]", flush=True)
    keys = [tuple(r["logits"].tolist()) for r in res.values()]
    assert len({tuple(r["img"]) for r in res.values()}) == len(res) and len(set(keys)) == len(res), \
        "images or logits not pairwise distinct"
    return res


def write_all(out, prog, cmds, timeout, stat_lines, res):
    os.makedirs(os.path.join(out, "prog"), exist_ok=True)
    pp = os.path.join(out, "prog", "prog.txt")
    textio.write_host(pp, prog.writes)
    textio.write_lines(os.path.join(out, "prog", "timeout.txt"), [str(timeout)])
    textio.write_lines(os.path.join(out, "prog", "sched.txt"), map(textio.sched_line, cmds))
    textio.write_lines(os.path.join(out, "prog", "stats.txt"), stat_lines)
    assert textio.read_host(pp) == prog.writes, "prog.txt read back differs"
    for i, r in res.items():
        d = os.path.join(out, f"img{i}")
        os.makedirs(d, exist_ok=True)
        textio.write_host(os.path.join(d, "img.txt"), r["img"])
        textio.write_lines(os.path.join(d, "logits.txt"), map(str, r["logits"].tolist()))
        textio.write_lines(os.path.join(d, "writes.txt"), map(textio.write_line, r["writes"]))
        assert textio.read_host(os.path.join(d, "img.txt")) == r["img"], "img.txt read back differs"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("out")
    ap.add_argument("--images", type=int, nargs="+", default=[60, 0, 61], help="VAL image indices")
    a = ap.parse_args()
    assert outside_repo(a.out), f"OUT {a.out} lies inside the repository"
    t0 = time.time()
    golden = Golden(a.ckpt)
    prog = program.build(golden)
    descs = schedule.from_table(prog.writes)
    cmds = list(schedule.commands(descs))
    try:
        res = run_images(golden, prog, a.images)
    except Mismatch as e:
        print(f"REFUSED: {e}; nothing written")
        sys.exit(1)
    rows = stats.collect(descs, {ad: v for sel, ad, v in prog.writes if sel == WGT}, cmds, prog.names, golden.model,
                         golden.model.stem.conv.cin)
    lines = stats.report(rows) + ["machine seconds per image: " + " ".join(f"img{i} {r['seconds']:.1f}"
                                                                             for i, r in res.items())]
    write_all(a.out, prog, cmds, schedule.timeout(descs), lines, res)
    print("\n".join(lines[-3:]))
    print(f"host writes {len(prog.writes)} (+ {len(next(iter(res.values()))['img'])} per image); "
          f"timeout {schedule.timeout(descs)}; wrote {a.out} [{time.time() - t0:.0f} s]")


if __name__ == "__main__":
    main()
