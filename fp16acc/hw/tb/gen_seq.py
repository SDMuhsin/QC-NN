#!/usr/bin/env python3
"""Vectors of tb_qf_seq.sv: layer tables, the environment the bench plays (the top around qf_seq) and the expected
command stream, which comes only from fp16acc.compile.schedule (`descriptors` reads the table as the sequencer does,
`commands` gives the records; formatted by textio.sched_line).

    python3 -I fp16acc/hw/tb/gen_seq.py --wr-lat W --go-wait G --out DIR (--ckpt CKPT | --tables N) [--seed 1]

W, G are those of the compiled bench (its QF_SEQ_CFG line).  --ckpt: the real table of the network of CKPT (20 passes,
program.descriptors), 2 images back to back.  --tables N: N random legal tables (seeded): 1 .. 32 passes (table 0 has
1, table 1 has 32), G over 1 .. 64 with 1, 15, 16, 17, 64 favoured, R small, every HL, stride 2, residual, relu, last
on the final entry only, wbase / pbase random within their widths such that every address fits the port; every third
table with a reset in the middle of a pass followed by a clean run of the same table (no reload).
Every table fills all 32 entries: the entries beyond `last` hold random 49-b garbage.
Environment per image: idle cycles before go (0 = go in the first idle cycle, images back to back); per pass the delay
d from the tag.last command to wr_last (1 .. 60: 1, values within the rest of the flush group, just above it and
anything up to 60) and four kinds of extra wr_last pulses that the sequencer must ignore (the real pulse, the first
one after the tag.last command, alone defines the expected stream and the barrier): a = a pulse in pass cycle a
before the tag.last command (-1: none), b = a pulse in the very cycle of the tag.last command, c = a second pulse c
cycles after the real one (0: none; it may fall after the launch of the next pass), e = a pulse in cycle e (0 .. 7)
of the pass, just after the previous pass's launch (-1: none); head_busy rising 1 .. 4 cycles after head_start, high 1 .. 40 cycles; go pulses and layer-table
writes while busy (cycle offsets from go up to GO_WAIT + the active cycles, so the sequencer is busy for sure; the
writes change a descriptor of a pass that runs, so honouring one would change the stream); `goedge`: go and a table
write in the last busy cycle (head_busy back at 0, idle still 0).

DIR/seq.txt (one record per line, decimal unless marked hex):
  QF_SEQ_VEC <wr_lat> <go_wait> <lines> <runs>        lines = every line of the file, this one included
  per run:
    run <nwr> <nimg> <ndist> <rst_pass> <rst_rec> <rst_len> <nrec>
    nwr lines   <addr> <data hex>                     table writes, one per cycle, while idle
    nimg times  <gap> <hrise> <hlen> <goedge> <npass>, then npass lines <d_p> <a_p> <b_p> <c_p> <e_p> (pass p's
                wr_last delay and extra pulses, see above)
    ndist lines <img> <offset> <go> <we> <addr> <data hex>
    nrec lines  textio.sched_line of every record of schedule.commands (cycles, barrier and head markers)
  rst_len > 0: image 0 is first played up to cycle rst_rec of pass rst_pass (counted from its first cycle), then
  rst_n = 0 for rst_len cycles, then the nimg images run.
"""
import argparse
import os
import random
import sys

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..")))
from fp16acc.compile import schedule, textio  # noqa: E402
from fp16acc.compile.layout import ADDR_W, DATA_W, LAYER, NMAP, NWORD, Desc, pack_desc  # noqa: E402

NTAB = 1 << ADDR_W[LAYER]
GARBAGE = 1 << DATA_W[LAYER]
WB, PB = 1 << 15, 1 << 10                                # wbase / pbase ranges = the w_addr / p_addr ports
G_SPECIAL = (1, 15, 16, 17, 64)
MAX_DELAY = 60


def rand_base(rng, span, used):
    """Base in [0, span - used]: the extremes a quarter of the time each, else uniform."""
    top = span - used
    return rng.choice((0, top, rng.randint(0, top), rng.randint(0, top)))


def rand_desc(rng, last):
    G = rng.choice(G_SPECIAL) if rng.random() < 0.5 else rng.randint(1, 64)
    hl = rng.choice([h for h in range(4) if G * (4 << h) <= NWORD])
    H = 4 << hl
    s = int(rng.random() < 0.35)
    R = min(rng.choice((1, 1, 2, 2, 3, 4, rng.randint(1, 64))), NWORD // (H >> s), 64)
    src, dst = rng.sample(range(NMAP), 2)
    res_en = int(not s and rng.random() < 0.4)
    res = rng.choice([m for m in range(NMAP) if m != src]) if res_en else rng.randrange(NMAP)
    return Desc(wbase=rand_base(rng, WB, R * G), pbase=rand_base(rng, PB, R), G=G, R=R, hl=hl, stride2=s, src=src,
                dst=dst, res=res, res_en=res_en, relu=rng.randrange(2), last=last)


def legal(d):
    """The rules of program.descriptors that the sequencer sees, plus every address within its port."""
    H, s = d.H, d.stride2
    return (d.G * H <= NWORD and d.R * (H >> s) <= NWORD and d.src != d.dst and max(d.src, d.dst, d.res) < NMAP
            and (not d.res_en or (d.res != d.src and not s)) and d.wbase + d.R * d.G <= WB and d.pbase + d.R <= PB)


def table_writes(rng, descs):
    """All NTAB entries (garbage beyond the last pass), in random order."""
    words = [pack_desc(d) for d in descs] + [rng.randrange(GARBAGE) for _ in range(NTAB - len(descs))]
    order = list(range(NTAB))
    rng.shuffle(order)
    return [(a, words[a]) for a in order], dict(enumerate(words))


def rest_of_flush(d):
    """Cycles of the flush group after its tag.last command."""
    np_ = min(d.H, schedule.ROWS)
    return schedule.ROWS - (np_ - 1 - d.stride2) - 1


def delay(rng, d):
    rest = rest_of_flush(d)
    return rng.choice((1, rng.randint(1, max(rest, 1)), rng.randint(rest + 1, rest + 3), rng.randint(1, MAX_DELAY)))


def tag_last_cycles(descs, cmds):
    """Per pass, the cycle index (within the pass) of its tag.last command."""
    tl = [None] * len(descs)
    idx = [0] * len(descs)
    for c in cmds:
        if c.kind == 0:
            if c.ln_vld and c.tag_last:
                tl[c.pas] = idx[c.pas]
            idx[c.pas] += 1
    assert all(t is not None for t in tl)
    return tl


def extra_pulses(rng, tl, wr_lat):
    """a, b, c, e of one pass (the wr_last pulses to ignore, see the module text)."""
    a = -1 if rng.random() < 0.4 else rng.choice((tl - 1, rng.randrange(tl), rng.randrange(tl)))
    b = int(rng.random() < 0.5)
    c = 0 if rng.random() < 0.4 else rng.randint(1, wr_lat + 8)
    e = -1 if rng.random() < 0.4 else rng.randint(0, 7)
    return a, b, c, e


def environment(rng, descs, words, go_wait, wr_lat, tl, nimg):
    """Image lines and disturbances (go / table writes while busy) of one run."""
    imgs, dist = [], []
    busy = go_wait + schedule.active_cycles(descs)
    for i in range(nimg):
        gap = 0 if rng.random() < 0.6 else rng.randint(1, 5)
        imgs.append(([gap, rng.randint(1, 4), rng.randint(1, 40), rng.randrange(2), len(descs)],
                     [(delay(rng, d), *extra_pulses(rng, t, wr_lat)) for d, t in zip(descs, tl)]))
        for _ in range(rng.randint(1, 4)):
            a = rng.randrange(len(descs))
            data = words[a] ^ (1 + rng.randrange(GARBAGE - 1))
            go, we = rng.choice(((1, 0), (0, 1), (1, 1)))
            dist.append((i, rng.randint(1, busy), go, we, a, data))
    return imgs, sorted(dist)


def records(words):
    descs = schedule.descriptors(words)
    cmds = list(schedule.commands(descs))
    for c in cmds:
        assert c.w_addr < WB and c.p_addr < PB and c.tag_word < NWORD and c.rs_word < NWORD, c
    return descs, cmds


def run_lines(rng, descs, go_wait, wr_lat, nimg, reset):
    """Lines of one run and its statistics."""
    wr, words = table_writes(rng, descs)
    model, cmds = records(words)
    assert model == descs
    imgs, dist = environment(rng, descs, words, go_wait, wr_lat, tag_last_cycles(descs, cmds), nimg)
    rp = rr = rl = 0
    if reset:
        rp = rng.randrange(len(descs))
        rr = rng.randrange(schedule.pass_cycles(descs[rp]))
        rl = rng.randint(1, 3)
    out = [f"run {len(wr)} {nimg} {len(dist)} {rp} {rr} {rl} {len(cmds)}"]
    out += [f"{a} {v:013x}" for a, v in wr]
    for head, dl in imgs:
        out += [" ".join(map(str, head))] + [" ".join(map(str, p)) for p in dl]
    out += [f"{i} {o} {g} {w} {a} {v:013x}" for i, o, g, w, a, v in dist]
    out += map(textio.sched_line, cmds)
    return out, len(descs), schedule.active_cycles(descs)


def real_descs(ckpt):
    from fp16acc.compile import program
    from fp16acc.net import Golden
    return program.descriptors(Golden(ckpt))


def random_tables(rng, n):
    tabs = []
    for k in range(n):
        npass = 1 if k == 0 else 32 if k == 1 else rng.randint(1, 32)
        descs = []
        while len(descs) < npass:
            d = rand_desc(rng, int(len(descs) == npass - 1))
            if legal(d):
                descs.append(d)
        tabs.append(descs)
    seen = [d for t in tabs for d in t]
    cov = dict(G=sorted({d.G for d in seen} & set(G_SPECIAL)), hl=sorted({d.hl for d in seen}),
               s=sorted({d.stride2 for d in seen}), res=sorted({d.res_en for d in seen}),
               relu=sorted({d.relu for d in seen}), passes=sorted({len(t) for t in tabs} & {1, 32}))
    if n >= 8:
        assert cov == dict(G=list(G_SPECIAL), hl=[0, 1, 2, 3], s=[0, 1], res=[0, 1], relu=[0, 1], passes=[1, 32]), cov
    return tabs


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--wr-lat", type=int, required=True)
    ap.add_argument("--go-wait", type=int, required=True)
    ap.add_argument("--out", required=True)
    src = ap.add_mutually_exclusive_group(required=True)
    src.add_argument("--ckpt")
    src.add_argument("--tables", type=int)
    ap.add_argument("--seed", type=int, default=1)
    a = ap.parse_args()
    rng = random.Random(a.seed)
    if a.ckpt:
        runs = [(real_descs(a.ckpt), 2, False)]
        assert len(runs[0][0]) == 20 and schedule.active_cycles(runs[0][0]) == 168256
    else:
        runs = [(t, rng.choice((1, 1, 2)), k % 3 == 2) for k, t in enumerate(random_tables(rng, a.tables))]
    body, npass, cyc = [], 0, 0
    for descs, nimg, reset in runs:
        lines, p, c = run_lines(rng, descs, a.go_wait, a.wr_lat, nimg, reset)
        body += lines
        npass += p * nimg
        cyc += c * nimg
    os.makedirs(a.out, exist_ok=True)
    textio.write_lines(os.path.join(a.out, "seq.txt"),
                       [f"QF_SEQ_VEC {a.wr_lat} {a.go_wait} {len(body) + 1} {len(runs)}"] + body)
    print(f"QF_SEQ_GEN {'real' if a.ckpt else 'random'} tables {len(runs)} images {sum(r[1] for r in runs)} "
          f"passes {npass} active cycles {cyc} resets {sum(r[2] for r in runs)} lines {len(body) + 1} seed {a.seed}")


if __name__ == "__main__":
    main()
