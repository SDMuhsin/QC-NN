"""Test suite of the compile package (CPU, VALIDATION images only):

    python3 -m fp16acc.compile.selftest CKPT [--images 60 0 61] [--dir DIR] [-k SUBSTRING]

One PASS / FAIL line per test, then `N passed, M failed`; exit status 1 on any failure.  --dir: where the file
round trip writes (default: a temporary directory removed afterwards); -k runs only the tests whose name contains it.
  pe_table            the machine's block table (1-bit flow decode) = fp16acc.oracle.pe_lane on all 129 codes
  program             counts (20 / 21 768 / 600 / 6 400), host-write total, descriptors read back = built
  files_roundtrip     prog.txt + img.txt + sched.txt written and parsed back give the same memories / records
  sched_cycles        records per pass = groups * max(G, 16) + 16 (also the total per image)
  sched_window        no window read of a map the same pass writes
  sched_residual      every residual pixel read comes no later than any write of that pixel in the pass
  machine_img<I>      machine == golden: every write, completeness, tag.last, logits, class; no saturation
  fault_<name>        a seeded fault (faults.NAMES) must make the machine disagree with the golden
"""
import argparse
import sys
import tempfile
import time

import numpy as np

from fp16acc import oracle
from fp16acc.net import Golden
from qc18bacc.compile.pe_code import DEC

from . import faults, program, schedule, textio
from .layout import FCB, FCW, LAYER, NCH, PAR, PAR_SLICES, WGT
from .machine import BLOCK, Machine
from .verify import Mismatch, val_images, verify


def t_pe_table():
    rng = np.random.default_rng(1)
    for code in range(BLOCK.shape[0]):
        a = rng.integers(-(1 << 40), 1 << 40, NCH).tolist()
        if (BLOCK[code] @ np.array(a)).tolist() != oracle.pe_lane(DEC[code], a):
            return False, f"code {code}"
    return True, f"{BLOCK.shape[0]} codes"


def t_program(prog):
    n = {s: sum(w[0] == s for w in prog.writes) for s in (LAYER, WGT, PAR, FCW, FCB)}
    got = dict(layer=n[LAYER], wgt=n[WGT], par=n[PAR] // PAR_SLICES, fcw=n[FCW])
    ok = schedule.from_table(prog.writes) == prog.descs and got == program.COUNTS and n[FCB] == 100
    return ok, f"{got}, fc bias {n[FCB]}; {len(prog.writes)} host writes; descriptors read back == built"


def memories(m):
    return dict(layer=m.layer, wgt=m.wgt, par=m.par, fcw=m.fcw, fcb=m.fcb), m.maps


def t_roundtrip(prog, img, d):
    iw = program.image_writes(img)
    textio.write_host(f"{d}/prog.txt", prog.writes)
    textio.write_host(f"{d}/img.txt", iw)
    cmds = list(schedule.commands(prog.descs))
    textio.write_lines(f"{d}/sched.txt", map(textio.sched_line, cmds))
    (a, ma), (b, mb) = memories(Machine(prog.writes + iw)), memories(
        Machine(textio.read_host(f"{d}/prog.txt") + textio.read_host(f"{d}/img.txt")))
    back = [textio.parse_sched(s) for s in textio.read_lines(f"{d}/sched.txt")]
    ok = a == b and np.array_equal(ma, mb) and back == cmds
    return ok, f"memories equal, {len(back)} schedule records equal"


def per_pass(cmds):
    out = {}
    for i, cmd in enumerate(cmds):
        if cmd.kind == schedule.CYCLE:
            out.setdefault(cmd.pas, []).append((i, cmd))
    return out


def t_cycles(descs, cmds):
    pp = per_pass(cmds)
    want = [len(schedule.geometry(d)) * max(d.G, 16) + 16 for d in descs]
    got = [len(pp[i]) for i in range(len(descs))]
    return got == want and sum(got) == schedule.active_cycles(descs), f"{sum(got)} active cycles per image"


def t_window(cmds):
    bad = [p for p, rec in per_pass(cmds).items()
           if {c.rd_map for _, c in rec if c.rd_en} & {c.tag_map for _, c in rec if c.ln_vld}]
    return not bad, f"passes reading a map they write: {bad}"


def t_residual(cmds):
    n, bad = 0, 0
    for rec in per_pass(cmds).values():
        first_write = {}
        for i, c in rec:
            if c.ln_vld:
                first_write.setdefault((c.tag_map, c.tag_word, c.tag_col), i)
        for i, c in rec:
            if c.rs_en:
                n += 1
                bad += first_write.get((c.rs_map, c.rs_word, c.rs_col), i) < i
    return n > 0 and not bad, f"{n} residual reads, {bad} after a write of their pixel"


def t_machine(golden, prog, img):
    r = verify(golden, prog.writes, img)
    ok = len(r["writes"]) == 76800 and r["sat"] == 0 and r["gsat"] == 0
    return ok, (f"{len(r['writes'])} writes == golden, logits ==, class {r['cls']}, sat {r['sat']} "
                f"[machine {r['seconds']:.1f} s]")


def t_fault(golden, name, img):
    with faults.inject(name):
        try:
            verify(golden, program.build(golden).writes, img)
        except Mismatch as e:
            return True, f"disagrees: {e}"
    return False, f"NOT detected ({faults.NAMES[name]})"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("--images", type=int, nargs="+", default=[60, 0, 61])
    ap.add_argument("--dir", default=None)
    ap.add_argument("-k", default="")
    a = ap.parse_args()
    t0 = time.time()
    golden = Golden(a.ckpt)
    prog = program.build(golden)
    imgs = val_images(a.images)
    cmds = list(schedule.commands(prog.descs))
    with tempfile.TemporaryDirectory() as tmp:
        d = a.dir or tmp
        tests = [("pe_table", t_pe_table), ("program", lambda: t_program(prog)),
                 ("files_roundtrip", lambda: t_roundtrip(prog, imgs[0], d)),
                 ("sched_cycles", lambda: t_cycles(prog.descs, cmds)), ("sched_window", lambda: t_window(cmds)),
                 ("sched_residual", lambda: t_residual(cmds))]
        tests += [(f"machine_img{i}", lambda img=img: t_machine(golden, prog, img)) for i, img in zip(a.images, imgs)]
        tests += [(f"fault_{n}", lambda n=n: t_fault(golden, n, imgs[0])) for n in faults.NAMES]
        tests = [(n, f) for n, f in tests if a.k in n]
        fails = 0
        for name, fn in tests:
            t = time.time()
            try:
                ok, msg = fn()
            except Exception as e:                               # a crashing test is a failing test
                ok, msg = False, f"{type(e).__name__}: {e}"
            fails += not ok
            print(f"{'PASS' if ok else 'FAIL'} {name}: {msg} [{time.time() - t:.1f} s]", flush=True)
    print(f"{len(tests) - fails} passed, {fails} failed ({time.time() - t0:.0f} s)")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
