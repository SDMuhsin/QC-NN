"""Machine: executes the host writes and the schedule on the chip's memories with the golden arithmetic.

Memories, filled ONLY by applying host writes (layout): layer table, weight words, parameter words (4 slices each),
FC words / biases, and the map store, 3 maps x 256 words x 32 pixel columns x 8 binary16 (the image writes land in
map R, word y, column x).  Every map word starts as POISON (a NaN pattern), so a read of a word no write of this
image produced shows up as a wrong result.

Per schedule record (schedule.Cmd), in this order:
  drain:  pe_capture: shadow <= acc as left by the EARLIER records;
          pe_shift: shadow[p] <= shadow[p + 1], shadow[15] <= 0;
          ln_vld: PE 0's shadow is laned with the 8 parameters of word p_addr, the residual pixel (map rs_map, word
          rs_word, column rs_col, read now) and ln_relu, and written as one pixel to (tag_map, tag_word, tag_col).
  chunk:  window read: row k = map rd_map word rd_word[k], +0 where rd_rmask[k] = 0; window column w (0 .. 17) = map
          column 16 rd_tile + w - 1, +0 where it lies outside 0 .. W-1 (W = 4 << rd_hl); no address clamping.
          PE p adds, for block j = 3 kh + kw of weight word w_addr, the terms of that block's code on window
          (row kh, column p + kw): term (k, t) adds t * fx(a[(i + k) mod 8]) to lane i (the 1-bit flow's decode = the
          PE's 10-b code); pe_first starts a new sum.
  BARRIER: next pass.   HEAD: fp16acc.arith.head on map X (word of (g, y) = 4 g + y) with the FC memory -> 100 logits.
Lanes (fp16acc.arith.lane) are evaluated per drain as one batch and its writes applied in drain order before the next
capture / marker: this models a write latency below one group (16 cycles); reads of the residual pixels precede.
Not modelled: latencies (FETCH_LAT, PE / lane pipelines), barrier length, head timing.
"""
import numpy as np
import torch

from fp16acc import arith
from fp16acc.conv import TAPS
from qc18bacc.compile.program import decode
from qc18bacc.compile.pe_code import STATES

from . import faults
from .layout import (FCB, FCW, HEAD_G, HEAD_HW, IMG, LAYER, MAPS, NCH, NCLS, NCOL, NMAP, NWORD, PAR, PAR_ENTRY,
                     PAR_SLICES, WGT, BW, mask, signed, pack_pixel, unpack_codes, unpack_par, unpack_pixel)
from .schedule import BARRIER, CYCLE, HEAD, ROWS

POISON = 0x7E00
WIN = ROWS + 2
FX = arith.fx(torch.arange(1 << 16)).numpy()                       # the 432 fx expanders as a table
_COEF = decode(np.arange(len(STATES)))                             # [129, 8]: coefficient of shift k
TAP_ROW = np.array([kh for kh, _ in TAPS])[:, None]               # block j = 3 kh + kw, PE p: window (kh, p + kw)
TAP_COL = np.array([kw for _, kw in TAPS])[:, None] + np.arange(ROWS)
BLOCK = _COEF[:, (np.arange(NCH)[None, :] - np.arange(NCH)[:, None]) % NCH]   # [code, lane i, input n] = coef[(n-i)%8]


class Machine:
    def __init__(self, writes, on_write=None):
        self.maps = np.full((NMAP, NWORD, NCOL, NCH), POISON, np.uint16)
        self.layer, self.wgt, self.par, self.fcw, self.fcb, self.pcache = {}, {}, {}, {}, {}, {}
        for w in writes:
            self.host(*w)
        self.acc = np.zeros((ROWS, NCH), np.int64)
        self.shadow = np.zeros_like(self.acc)
        self.pending, self.writes, self.on_write = [], [], on_write
        self.pas, self.sat, self.logits = 0, 0, None

    def host(self, sel, addr, data):
        if sel == LAYER:
            self.layer[addr] = data
        elif sel == WGT:
            self.wgt[addr] = data
        elif sel == PAR:
            s = PAR_SLICES - 1 - (addr & 3) if faults.on("par_slice_reversed") else addr & 3
            self.par.setdefault(addr >> 2, [None] * PAR_SLICES)[s] = data
        elif sel == FCW:
            self.fcw[addr] = data
        elif sel == FCB:
            self.fcb[addr] = data
        else:
            assert sel == IMG
            self.maps[MAPS["R"], addr >> 5, addr & 31] = unpack_pixel(data)

    def params(self, word):
        """8 x (gm, gs, h) of parameter word `word` (decoded once: the memory is written only before the run)."""
        if word not in self.pcache:
            sl = self.par[word]
            self.pcache[word] = [unpack_par(sl[i // 2] >> PAR_ENTRY * (i % 2) & mask(PAR_ENTRY)) for i in range(NCH)]
        return self.pcache[word]

    def window(self, cmd):
        w = 4 << cmd.rd_hl
        cols = 16 * cmd.rd_tile + np.arange(WIN) - (0 if faults.on("window_col_shift") else 1)
        inside = (cols >= 0) & (cols < w)
        if faults.on("mask_to_clamp"): cols, inside = cols.clip(0, w - 1), np.ones(WIN, bool)
        win = np.zeros((3, WIN, NCH), np.uint16)
        for k in range(3):
            if cmd.rd_rmask[k]:
                win[k, inside] = self.maps[cmd.rd_map, cmd.rd_word[k], cols[inside]]
        return win

    def terms(self, cmd):
        codes = unpack_codes(self.wgt[cmd.w_addr])
        assert max(codes) < len(STATES), f"illegal block code at weight word {cmd.w_addr}"
        a = FX[self.window(cmd)]
        blk = a[TAP_ROW, TAP_COL]                                   # [block j, PE p, input n]
        return np.matmul(blk, BLOCK[codes].transpose(0, 2, 1)).sum(0)

    def lanes(self):
        """Lane the pending drain as one batch, then write its pixels in drain order."""
        if not self.pending:
            return
        acc, par, res, relu, tags = zip(*self.pending)
        assert len(set(relu)) == 1 and len({r is None for r in res}) == 1
        gm, gs, h = (torch.tensor(np.array(par)[:, :, k]) for k in range(3))
        r = None if res[0] is None else torch.tensor(np.array(res, np.int64))
        y, sat = arith.lane(torch.tensor(np.array(acc)), gm, gs, h, r, bool(relu[0]))
        self.sat += int(sat.sum())
        for (m, word, col, last), v in zip(tags, y.numpy().astype(np.uint16)):
            assert m < NMAP and word < NWORD and col < NCOL, (m, word, col)
            self.maps[m, word, col] = v
            w = (self.pas, m, word, col, pack_pixel(v), last)
            self.writes.append(w)
            if self.on_write:
                self.on_write(w)
        self.pending = []

    def head(self):
        x = self.maps[MAPS["X"], :HEAD_G * HEAD_HW, :HEAD_HW].reshape(HEAD_G, HEAD_HW, HEAD_HW, NCH)
        x = torch.from_numpy(x.transpose(0, 3, 1, 2).reshape(1, HEAD_G * NCH, HEAD_HW, HEAD_HW).astype(np.int64))
        w8 = [[signed(self.fcw[g << 7 | k] >> 8 * i, 8) for g in range(HEAD_G) for i in range(NCH)]
              for k in range(NCLS)]
        b = [signed(self.fcb[k], BW) for k in range(NCLS)]
        return arith.head(x, torch.tensor(w8), torch.tensor(b))[1][0]

    def run(self, cmds):
        """Consume the records one by one -> (writes [(pass, map, word, col, data, last)], logits [100])."""
        for cmd in cmds:
            if cmd.kind != CYCLE:
                self.lanes()
                if cmd.kind == BARRIER:
                    self.pas += 1
                else:
                    assert cmd.kind == HEAD
                    self.logits = self.head()
                continue
            if cmd.pe_capture:
                self.lanes()
                self.shadow = self.acc.copy()
            elif cmd.pe_shift:
                self.shadow = np.concatenate([self.shadow[1:], np.zeros((1, NCH), np.int64)])
            if cmd.ln_vld:
                res = self.maps[cmd.rs_map, cmd.rs_word, cmd.rs_col].astype(np.int64) if cmd.rs_en else None
                self.pending.append((self.shadow[0].copy(), self.params(cmd.p_addr), res, cmd.ln_relu,
                                     (cmd.tag_map, cmd.tag_word, cmd.tag_col, cmd.tag_last)))
            if cmd.pe_valid:
                t = self.terms(cmd)
                self.acc = t if cmd.pe_first else self.acc + t
        return self.writes, self.logits
