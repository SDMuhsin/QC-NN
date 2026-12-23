"""Measured cycle model of the block-6 int8 leaf PE (hw/rd/rtl/lpe_i8*), shared by rdpipe (PE counts, cost) and hw/rd/tb/rate_i8.py (report).

Per (image, pixel, chunk) the plane mask = the bit planes whose 288-b patch is not all zero (what lpe_i8_seq skips).  A code row of that
chunk takes max(1, popcount(mask)) cycles (an empty chunk still takes one dummy cycle).  PE p of an n-PE layer runs the consecutive rows
split(units, n)[p]; row r belongs to chunk r mod nchunk.  The engine starts all PEs of a layer together, so a pixel takes the max over the
PEs of the sum of their rows plus the carry wait of the PE (below) plus PIX_BUBBLE idle cycles (the registered start handshake of
lpe_i8_chain).  Cycles per image = sum over pixels.
Carry wait.  The lead-out item of PE p (first row of its last, cut group) waits until the lead-in sum of PE p + 1 (its rows up to the end of the
cut group) is valid, CARRY_LAT cycles after the last lead-in item: w_p = max(0, t_last_in(p + 1) + CARRY_LAT - t_out(p)), t_out = cycles of the
rows of p before the lead-out row.  On real images w = 0 for every pixel (rate_i8.py prints the minimum slack, carry_slack); it is non-zero
only for a skewed chunk cost (chunk 0 empty, the others dense), where it is modelled here and checked against the bench: the model gives 41,856 (b6.c2 skew, 63 PEs) and 38,021 (b6.c1 worst, 61 PEs), the bench's carry-wait counters.
The cycles of an image differ (zero-plane skip depends on the image): the model value is a statistic over the measured images, `q` = None the
mean, else the q-th percentile (100 = the worst image), see stat().
"""
import hashlib
import os

import torch

from . import dataflow as D

CARRY_LAT = 14      # [M] lpe_i8 DLY + 5: the lead-in sum is valid this many cycles after its last item (rtl/lpe_i8.sv; DLY = AHEAD + 5 = 9)
NO_CARRY = 1 << 30  # carry_slack of a PE boundary that cuts no group (no lead-out)
PIX_BUBBLE = 4      # [M] cycles per pixel in which every PE of an lpe_i8_chain is idle (start handshake; bench CYC line "all-idle cycles per pixel" 3.97)


def split(units, n):
    """consecutive unit blocks of n PEs: [(r0, r1)]"""
    return [(p * units // n, (p + 1) * units // n) for p in range(n)]


def i8_passes(prog):
    return [p for p in prog.passes if p.k and p.inb == 8 and p.kind != "stem"]


def units_of(p):
    return (p.cout // 8) * p.nchunk


def real_planes(prog, p, x, dev, Ws):
    """the 8 bit planes [(float map [N, cin, H, W], is sign plane)] of the input of pass p on the images x (all earlier passes run)."""
    bf = D.Bufs(len(x), dev)
    D.load_image(prog, bf, x, dev)
    for q in prog.passes:
        if q is p:
            break
        D.do_pass(prog, q, bf, Ws, dev, {})
    Li = p.Hin * p.Win
    return [(D.nchw(bf.read(p.src, Li, p.cin, plane=b), p.Hin, p.Win).float(), b == 7) for b in range(8)]


def stat(x, q=None):
    """statistic of the per-image values x [N]: the mean (q None) or the q-th percentile (nearest rank upwards, 100 = maximum)."""
    if q is None:
        return x.mean().item()
    return torch.quantile(x, q / 100.0, interpolation="higher").item()


def plane_counts(p, planes):
    """non-zero plane count per (image, pixel, chunk) [k, L, nchunk] (int8) of the 8 bit planes of a pass input."""
    return torch.stack([D.patches(m, p).any(-1) for m, _ in planes], -1).sum(-1).to(torch.int8).cpu()


class Rate:
    """non-zero plane counts cnt[name] = [N, L, nchunk] (int8) of the int8 passes -> cycles of any PE count n."""

    def __init__(self, cnt, images=None):
        self.cnt = cnt
        self.images = images            # (n, sha256 of the image bytes) of the measured set, None for synthetic counts
        self._cs = {}

    def fingerprint(self):
        """the measured image set and a hash of the plane counts: two runs with equal fingerprints have equal cycle models."""
        h = hashlib.sha256()
        for k in sorted(self.cnt):
            h.update(self.cnt[k].numpy().tobytes())
        n, sha = self.images
        return f"images [0:{n}] sha256 {sha[:16]}, plane counts sha256 {h.hexdigest()[:16]}"

    def _cum(self, p):
        """[N, L, units + 1] running sum of the row cycles in row order (row r = chunk r mod nchunk)."""
        if p.name not in self._cs:
            row = self.cnt[p.name].long().clamp(min=1)
            idx = torch.arange(units_of(p)) % p.nchunk
            self._cs[p.name] = torch.nn.functional.pad(row[:, :, idx].cumsum(-1), (1, 0))
        return self._cs[p.name]

    def carry_slack(self, p, n):
        """[N, L, n - 1] slack t_out(p) - t_last_in(p + 1) - CARRY_LAT of every PE boundary; a lead-out waits max(0, -slack) cycles.  A boundary
        that does not cut a group has no lead-out: its slack is NO_CARRY."""
        cs, nch = self._cum(p), p.nchunk
        blk = split(units_of(p), n)
        out = []
        for (a, b), _ in zip(blk[:-1], blk[1:]):
            if b % nch == 0:
                out.append(torch.full(cs.shape[:2], NO_CARRY, dtype=torch.long))
                continue
            m, e = b - b % nch, b + nch - b % nch
            out.append((cs[..., m] - cs[..., a]) - (cs[..., e] - cs[..., b] - 1) - CARRY_LAT)
        return torch.stack(out, -1) if out else torch.zeros(*cs.shape[:2], 0, dtype=torch.long)

    def per_image(self, p, n):
        """(lockstep incl. the carry wait and the start bubble, perfectly balanced) cycles per image [N] of pass p on n PEs."""
        cs = self._cum(p)
        per_pe = torch.stack([cs[..., b] - cs[..., a] for a, b in split(units_of(p), n)], -1)       # [N, L, n]
        wait = (-self.carry_slack(p, n)).clamp(min=0)
        busy = per_pe.clone()
        busy[..., :-1] += wait
        L = per_pe.shape[1]
        return busy.max(-1).values.sum(-1) + PIX_BUBBLE * L, per_pe.float().mean(-1).sum(-1)

    def carry_wait(self, p, n):
        """carry-wait cycles per image [N], summed over the PEs and pixels (the bench's counter)."""
        return (-self.carry_slack(p, n)).clamp(min=0).sum((-1, -2))

    def cycles(self, p, n, q=None):
        """cycles per image of pass p on n PEs (lockstep max over the PEs + start bubble, without the row turn-around): the mean over the
        measured images (q None) or their q-th percentile (stat)."""
        return stat(self.per_image(p, n)[0].float(), q)

    def dist(self, p, n):
        """(mean, p50, p95, p99, max) of the cycles per image of pass p on n PEs."""
        x = self.per_image(p, n)[0].float()
        return (x.mean().item(), *(stat(x, q) for q in (50, 95, 99, 100)))

    def planes(self, p):
        """mean non-zero planes per (pixel, chunk)."""
        return self.cnt[p.name].float().mean().item()


@torch.no_grad()
def measure(prog, val, images=96, dev="cuda", batch=16, hook=None, cache=None):
    """Rate of every int8 pass on val[0][:images].  hook(p, planes, k), if given, sees each batch of planes (golden tile statistics).
    cache: file of the measured plane counts (torch.save); used when it exists for the same image set (count and sha256 of the image bytes),
    written otherwise - the measurement is deterministic, the cache only saves the 10,000-image pass."""
    ident = (images, hashlib.sha256(val[0][:images].cpu().numpy().tobytes()).hexdigest())
    if cache and not hook and os.path.exists(cache):
        saved = torch.load(cache)
        if saved["images"] == ident and set(saved["cnt"]) == {p.name for p in i8_passes(prog)}:
            return Rate(saved["cnt"], ident)
    Ws = {q.name: D.PEWeights(q, dev) for q in prog.passes if q.k}
    cnt = {}
    for p in i8_passes(prog):
        parts = []
        for i0 in range(0, images, batch):
            x = val[0][i0:min(i0 + batch, images)]
            planes = real_planes(prog, p, x, dev, Ws)
            parts.append(plane_counts(p, planes))
            if hook:
                hook(p, planes, len(x), Ws[p.name])
        cnt[p.name] = torch.cat(parts)
    if cache and not hook:
        torch.save(dict(images=ident, cnt=cnt), cache)
    return Rate(cnt, ident)
