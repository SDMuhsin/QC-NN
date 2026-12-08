"""Machine vs golden on one image: every map write, map completeness, the tag.last marks, the logits and the class.

A write (pass, map, word, col, data) is compared, as it happens, with the golden trace y of that pass at channel group
g = word // Hout, row word % Hout, column col (Hout, Wout, channels and the destination map from the GOLDEN pass,
not from the descriptor); the first disagreement raises Mismatch.  At the end: every pass wrote every pixel word of
its map exactly once, tag.last is set exactly on the final write of each pass, the 100 logits are equal and so is the
host class (Golden.classify).
Images: VALIDATION split only (qc18b.data.split, the held-out 5 000 of the train file); the test file is never read.
"""
import time

import torch

from fp16acc.net import image
from qc18b import data

from . import schedule
from .layout import MAPS, NCH, pack_pixel
from .machine import Machine
from .program import image_writes


class Mismatch(Exception):
    pass


def val_images(indices):
    """VAL indices -> binary16 images [N, 8, 32, 32] (the host conversion fp16acc.net.image)."""
    _, (x, _) = data.split("cpu")
    return image(x[list(indices)])


class Checker:
    def __init__(self, golden, trace):
        self.names = [p.name for p in golden.passes]
        self.exp = [(MAPS[p.dst], trace[p.name]["y"][0]) for p in golden.passes]
        self.seen = [set() for _ in self.names]
        self.last = [[] for _ in self.names]

    def __call__(self, w):
        pas, m, word, col, v, last = w
        if pas >= len(self.exp):
            raise Mismatch(f"write after the last pass: map {m} word {word} col {col}")
        dst, y = self.exp[pas]
        c, ho, wo = y.shape
        g, row = divmod(word, ho)
        at = f"pass {pas} {self.names[pas]} map {m} word {word} col {col}"
        if m != dst or g >= c // NCH or col >= wo:
            raise Mismatch(f"{at}: outside the golden map")
        if (word, col) in self.seen[pas]:
            raise Mismatch(f"{at}: written twice")
        self.seen[pas].add((word, col))
        self.last[pas].append(last)
        e = pack_pixel(y[NCH * g:NCH * (g + 1), row, col].tolist())
        if v != e:
            raise Mismatch(f"{at} (group {g} row {row}): {v:032x} != golden {e:032x}")

    def finish(self, logits, golden_logits, golden):
        for pas, (_, y) in enumerate(self.exp):
            c, ho, wo = y.shape
            if len(self.seen[pas]) != c // NCH * ho * wo:
                raise Mismatch(f"pass {pas} {self.names[pas]}: {len(self.seen[pas])} of {c // NCH * ho * wo} words")
            if sum(self.last[pas]) != 1 or not self.last[pas][-1]:
                raise Mismatch(f"pass {pas} {self.names[pas]}: tag.last not exactly on the final write")
        if logits is None or not torch.equal(logits, golden_logits[0]):
            raise Mismatch("logits differ")
        cls = golden.classify(logits[None])
        if not torch.equal(cls, golden.classify(golden_logits)):
            raise Mismatch("class differs")
        return int(cls[0])


def verify(golden, prog_writes, img):
    """Program host writes + one image [8, 32, 32] -> dict(writes, logits, cls, sat, gsat, ge31, seconds); raises
    Mismatch on any disagreement.  The schedule comes from the descriptors in the machine's layer table."""
    tr = {}
    gl, counts = golden.forward(img[None], trace=tr)
    chk = Checker(golden, tr)
    t = time.time()
    m = Machine(prog_writes + image_writes(img), on_write=chk)
    writes, logits = m.run(schedule.commands(schedule.descriptors(m.layer)))
    sec = time.time() - t
    cls = chk.finish(logits, gl, golden)
    return dict(writes=writes, logits=logits, cls=cls, sat=m.sat, gsat=counts["sat"], ge31=counts["e31"],
                seconds=sec)
