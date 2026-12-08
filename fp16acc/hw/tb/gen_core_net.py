#!/usr/bin/env python3
"""Source B of tb_qf_core.sv: segments of the chip's command stream on one real image, with the core's inputs exactly
as the top presents them and the expected outputs of the executable machine (fp16acc.compile.machine, whose writes the
compile selftest proves equal to the golden).  torch, CPU, local only; VALIDATION images only.

    python3 -I fp16acc/hw/tb/gen_core_net.py --ckpt CKPT --lat LAT --col-lat CL --lane-lat LL [--image 60] --out DIR

The machine runs the whole schedule of the image (program.build + the image writes; schedule from its layer table),
one record at a time (Machine.run on a one-record list: the same state updates as one run over the stream).  For a
record inside a SEGMENT (below) the core's inputs are taken from the machine at that record: win16 = Machine.window
(masked) and cd = the weight word w_addr (pe_valid records; else not driven / 0), pe_* / ln_vld / ln_relu, ln_tag =
{last, map, word, col}, ln_par = the 448-b parameter word p_addr (its 4 host slices), ln_res = the residual pixel
(rs_en) or 0.  Expected per ln_vld record: y = the machine's write of that pixel (writes come in ln_vld order), tag =
the write's (map, word, col, last), sat = 0 (the machine's saturation count must not move on this image), plus PE 0's
shadow; gen_core.write asserts all four equal to source A's reference on the same stream.
Stream: 3 reset cycles, the segments separated by LAT + 2 idle cycles, LAT + 1 idle cycles at the end.  A segment
starts at the first record of a pass and runs a number of whole groups (the drains of all but its last group are
laned), or the whole pass with its flush group (None).
"""
import argparse
import os
import sys
from array import array
from collections import OrderedDict

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..")))
import torch  # noqa: E402

from fp16acc.compile import program, schedule  # noqa: E402
from fp16acc.compile.layout import PAR_SLICES, DATA_W, PAR, pack_pixel, unpack_codes  # noqa: E402
from fp16acc.compile.machine import Machine  # noqa: E402
from fp16acc.compile.verify import val_images  # noqa: E402
from fp16acc.hw.tb.gen_core import ACC_W, write  # noqa: E402
from fp16acc.net import Golden  # noqa: E402

# (pass, whole groups; None = the whole pass with its flush group)
SEGMENTS = (
    ("stem", None),            # W = 32, G = 1 (GL 16), 512 groups
    ("blocks.0.c1", 32),       # W = 32, G = 8
    ("blocks.0.c2", 32),       # identity residual, in place (residual map = destination map)
    ("blocks.2.sc", 32),       # stride 2, 1x1, signed output (no relu)
    ("blocks.2.c1", 32),       # stride 2, 3x3
    ("blocks.2.c2", 32),       # W = 16, G = 16, residual from map R
    ("blocks.4.c2", 24),       # W = 8, G = 32, residual from map R
    ("blocks.7.c2", None),     # W = 4, G = 64, 256 groups, flush group with tag.last
)


def idle():
    return dict(rst=1, v=0, f=0, c=0, s=0, l=0, relu=0, tag=0, cd=[0] * 9, win=None, par=0, res=0)


def record(m, cmd):
    """The machine's record -> the core's input cycle (before the record runs: window and codes)."""
    x = idle()
    x.update(v=cmd.pe_valid, f=cmd.pe_first, c=cmd.pe_capture, s=cmd.pe_shift)
    if cmd.pe_valid:
        x.update(cd=unpack_codes(m.wgt[cmd.w_addr]), win=array("H", m.window(cmd).reshape(-1).tolist()))
    if cmd.ln_vld:
        x.update(l=1, relu=cmd.ln_relu, tag=cmd.tag_last << 15 | cmd.tag_map << 13 | cmd.tag_word << 5 | cmd.tag_col,
                 par=sum(s << (DATA_W[PAR] * i) for i, s in enumerate(m.par[cmd.p_addr])))
        assert len(m.par[cmd.p_addr]) == PAR_SLICES
    return x


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ckpt", required=True)
    ap.add_argument("--lat", type=int, required=True)
    ap.add_argument("--col-lat", type=int, required=True)
    ap.add_argument("--lane-lat", type=int, required=True)
    ap.add_argument("--image", type=int, default=60, help="VALIDATION index")
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    torch.set_grad_enabled(False)
    golden = Golden(a.ckpt)
    prog = program.build(golden)
    img = val_images([a.image])[0]                              # VALIDATION split only
    m = Machine(prog.writes + program.image_writes(img))
    descs = schedule.descriptors(m.layer)
    assert len(descs) == len(prog.names)
    seg = OrderedDict(SEGMENTS)
    limit = {i: (None if seg[n] is None else seg[n] * schedule.group_len(d))
             for i, (n, d) in enumerate(zip(prog.names, descs)) if n in seg}
    assert len(limit) == len(seg)

    cyc = [dict(idle(), rst=0) for _ in range(3)]
    laned = []                    # (cycle, segment, global ln_vld index, tag, shadow lanes)
    stats = OrderedDict((n, [0, 0]) for n in seg)
    nln, rec, pas = 0, 0, -1
    for cmd in schedule.commands(descs):
        if cmd.kind == schedule.CYCLE and cmd.pas != pas:
            pas, rec = cmd.pas, 0
            if pas in limit:
                cyc += [idle() for _ in range(a.lat + 2)]
        take = cmd.kind == schedule.CYCLE and pas in limit and (limit[pas] is None or rec < limit[pas])
        x = record(m, cmd) if take else None
        sat0 = m.sat
        m.run([cmd])
        assert m.sat == sat0, "a saturation on this image (record %s)" % (cmd,)
        if cmd.kind != schedule.CYCLE:
            continue
        rec += 1
        if take:
            name = prog.names[pas]
            if cmd.rs_en:
                x["res"] = pack_pixel(m.maps[cmd.rs_map, cmd.rs_word, cmd.rs_col].tolist())
            if cmd.pe_valid:
                assert list(x["win"]) == m.window(cmd).reshape(-1).tolist(), "window changed within the record"
            if cmd.ln_vld:
                laned.append((len(cyc), name, nln, x["tag"], [int(v) & ((1 << ACC_W) - 1) for v in m.shadow[0]]))
                stats[name][1] += 1
            stats[name][0] += 1
            cyc.append(x)
        nln += cmd.ln_vld
    assert m.logits is not None and len(m.writes) == nln
    cyc += [idle() for _ in range(a.lat + 1)]

    expect = {}
    for n, name, k, tag, shadow in laned:
        _, mp, word, col, data, last = m.writes[k]
        assert tag == last << 15 | mp << 13 | word << 5 | col, "%s: tag %x, machine write %s" % (name, tag, m.writes[k])
        expect[n] = (data, tag, 0, shadow)
    _, _, nl, _ = write(cyc, a.lat, a.col_lat, a.lane_lat, a.out, expect)
    assert nl == len(expect) > 0
    print("QF_CORE_GEN B cycles %d laned %d lat %d image %d segments (cycles/laned): %s" % (
        len(cyc), nl, a.lat, a.image, " ".join("%s %d/%d" % (n, c, l) for n, (c, l) in stats.items())))


if __name__ == "__main__":
    main()
