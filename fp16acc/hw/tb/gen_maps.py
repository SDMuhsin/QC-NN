#!/usr/bin/env python3
"""Command streams + plain Python model of the three feature maps for tb_qf_maps.sv.

    python3 -I fp16acc/hw/tb/gen_maps.py --fetch FETCH_LAT --wrlat WR_LAT [--n 20000] [--seed 1] --out DIR

FETCH_LAT / WR_LAT as compiled (run_tb_maps.sh asks the bench for qf_mem_pkg's values).  The model is a dictionary
(map, word, pixel column) -> 128-b word (absent = 0, the RAM content after configuration); it is written from the
port definitions, not from the RTL structure:
  write of cycle c (map, word, col, data): visible to every read command of cycle >= c + WR_LAT (all copies).
  window read of cycle n -> win16 seen after the clock edge of cycle n + FETCH_LAT - 1: row k, window column w, the
      128-b word at bit (k*18 + w)*128 = word rd_word[k], map column 16 t + w - 1 of map rd_map, or 0 when row k is
      masked or that column is outside 0 .. (4 << hl) - 1.
  pixel read of cycle n -> rs_data (same timing) = word rs_word, column rs_col of map rs_map; 0 when rs_en = 0.
The streams keep the callers' contract: rd_map != rs_map when both reads are enabled; no read command of a word
(window: map, word of an unmasked row, any column; pixel: map, word, column) in cycles c .. c + WR_LAT - 1 after
a write of it in cycle c.
DIR/stim.txt per cycle (hex): rd_en rd_map rd_word(24 b, row k at [8k+7:8k]) rd_rmask rd_tile rd_hl rs_en rs_map
rs_word rs_col wr_vld wr_map wr_word wr_col wr_data.  DIR/exp.txt per cycle, after its clock edge:
<win defined 0/1> <win16 hex or 0> <rs defined 0/1> <rs_data hex>.  Last, DIR/cfg.txt: the line
"QF_MAPS_CFG fetch FETCH_LAT wr WR_LAT" (the bench's +cfg line; run_tb_maps.sh runs a directory only if they are equal).
Sections: host image (map R = 2, word y, column x, 1 024 writes) with reads of the never-written maps X / A2;
random traffic on a small word pool; a sweep of every W (4 << hl) x tile x row mask; writes followed by a read
exactly WR_LAT cycles later (window and pixel) of a changed word.  WR_LAT is checked as an upper bound only: no
legal read (none in cycles c .. c + WR_LAT - 1) can see a write that reaches the RAMs earlier than WR_LAT promises.
"""
import argparse
import os
import random


def rand_h(rng):
    """A binary16 pattern: mostly finite values, some zeros, subnormals, 0x7BFF, E = 31 patterns."""
    r = rng.random()
    if r < 0.1:
        return 0
    if r < 0.2:
        return rng.randrange(1, 1024) | (rng.randrange(2) << 15)
    if r < 0.25:
        return 0x7BFF
    if r < 0.3:
        return 0x7C00 | rng.randrange(1024) | (rng.randrange(2) << 15)
    return rng.randrange(1 << 16)


def rand_word(rng, nch=8):
    return sum(rand_h(rng) << (16 * i) for i in range(nch))


class Stream:
    def __init__(self, wrlat, rng):
        self.wrlat, self.rng = wrlat, rng
        self.cyc = []
        self.pool = []                     # written (map, word, col)
        self.pending_wr = None             # the write of the cycle being built

    def busy(self, m, word, col=None):
        """True if a write of (m, word[, col]) is in cycles n - WR_LAT + 1 .. n (n = the cycle being built)."""
        n = len(self.cyc)
        for c in range(max(0, n - self.wrlat + 1), n + 1):
            w = self.pending_wr if c == n else self.cyc[c]["wr"]
            if w and w[0] == m and w[1] == word and (col is None or w[2] == col):
                return True
        return False

    def legal_rd(self, rd):
        m, words, rmask = rd[0], rd[1], rd[2]
        return not any(rmask >> k & 1 and self.busy(m, words[k]) for k in range(3))

    def add(self, wr=None, rd=None, rs=None):
        """wr (map, word, col, data); rd (map, words[3], rmask, tile, hl); rs (map, word, col).  Illegal reads are
        dropped (the caller retries), so the stream always keeps the contract."""
        self.pending_wr = wr
        if rd and not self.legal_rd(rd):
            rd = None
        if rs and self.busy(*rs):
            rs = None
        if rd and rs and rd[0] == rs[0]:
            rs = None
        self.cyc.append(dict(wr=wr, rd=rd, rs=rs))
        self.pending_wr = None
        if wr:
            self.pool.append(wr[:3])
        return rd, rs

    # random command pieces
    def pick(self):
        rng = self.rng
        if self.pool and rng.random() < 0.8:
            return rng.choice(self.pool)
        return rng.randrange(3), rng.randrange(256), rng.randrange(32)

    def rand_rd(self, m=None):
        rng = self.rng
        hl = rng.randrange(4)
        tile = rng.randrange(2) if hl == 3 or rng.random() < 0.1 else 0
        if rng.random() < 0.5:             # realistic: rows y - 1 .. y + 1 of group g, borders masked
            h = 4 << hl
            m0, word, _ = self.pick()
            g, y = word // h, word % h
            words, rmask = [], 0
            for k in range(3):
                r = y - 1 + k
                if 0 <= r < h:
                    words.append(g * h + r)
                    rmask |= 1 << k
                else:
                    words.append(rng.randrange(256))
        else:
            m0 = self.pick()[0]
            words = [self.pick()[1] for _ in range(3)]
            rmask = rng.randrange(8)
        return (m0 if m is None else m), words, rmask, tile, hl

    def rand_rs(self, avoid=None):
        m, word, col = self.pick()
        if m == avoid:
            m = (m + 1 + self.rng.randrange(2)) % 3
        return m, word, col


def build(n, wrlat, rng):
    st = Stream(wrlat, rng)
    earliest = 0
    # host image: map R (2), word y, column x; reads of the never-written maps X (0) / A2 (1)
    for y in range(32):
        for x in range(32):
            rd = st.rand_rd(m=rng.randrange(2)) if rng.random() < 0.6 else None
            rs = (1 - rd[0] if rd else rng.randrange(2), rng.randrange(256), rng.randrange(32)) \
                if rng.random() < 0.5 else None
            st.add(wr=(2, y, x, rand_word(rng, 3)), rd=rd, rs=rs)
    # random traffic
    for _ in range(n):
        wr = None
        if rng.random() < 0.4:
            m, word, col = st.pick() if rng.random() < 0.5 else (rng.randrange(3), rng.randrange(64),
                                                                    rng.randrange(32))
            wr = (m, word, col, rand_word(rng))
        rd = st.rand_rd() if rng.random() < 0.7 else None
        rs = st.rand_rs(avoid=rd[0] if rd else None) if rng.random() < 0.6 else None
        st.add(wr=wr, rd=rd, rs=rs)
    # every W x tile x row mask, rows from written words
    for hl in range(4):
        for tile in range(2):
            for rmask in range(8):
                m = rng.randrange(3)
                words = [st.pick()[1] for _ in range(3)]
                for _ in range(8):
                    if st.legal_rd((m, words, rmask)):
                        break
                    st.add()
                st.add(rd=(m, words, rmask, tile, hl))
    # write, then read the changed word exactly WR_LAT cycles later (pixel read, then window read as row k)
    for i in range(96):
        m, word, col = rng.randrange(3), rng.randrange(256), rng.randrange(32)
        st.add(wr=(m, word, col, rand_word(rng)))
        for _ in range(wrlat - 1):
            st.add()
        if i % 2 == 0:
            got = st.add(rs=(m, word, col))[1]
        else:
            k = i // 2 % 3
            words = [rng.randrange(256) for _ in range(3)]
            words[k] = word
            got = st.add(rd=(m, words, 1 << k | rng.randrange(8), int(col >= 16), 3))[0]
        assert got, "earliest read dropped"
        earliest += 1
    return st.cyc, earliest


def simulate(cyc, fetch, wrlat, fs, fe):
    mem = {}
    nexp = len(cyc) + fetch                # idle tail: every read reaches the outputs
    exp = [None] * nexp
    cov = dict(win_reads=0, pix_reads=0, writes=0, unwritten_words=0, written_words=0, combos=set())
    for n in range(nexp):
        x = cyc[n] if n < len(cyc) else dict(wr=None, rd=None, rs=None)
        c = n - wrlat                      # the write of cycle n - WR_LAT becomes visible now
        if 0 <= c < len(cyc) and cyc[c]["wr"]:
            m, word, col, d = cyc[c]["wr"]
            mem[(m, word, col)] = d
        wr, rd, rs = x["wr"], x["rd"], x["rs"]
        fs.write("%x %x %06x %x %x %x %x %x %02x %02x %x %x %02x %02x %032x\n" % (
            int(rd is not None), rd[0] if rd else 0, sum(w << (8 * k) for k, w in enumerate(rd[1])) if rd else 0,
            rd[2] if rd else 0, rd[3] if rd else 0, rd[4] if rd else 0,
            int(rs is not None), rs[0] if rs else 0, rs[1] if rs else 0, rs[2] if rs else 0,
            int(wr is not None), wr[0] if wr else 0, wr[1] if wr else 0, wr[2] if wr else 0, wr[3] if wr else 0))
        cov["writes"] += wr is not None
        win = None
        if rd:
            m, words, rmask, tile, hl = rd
            cov["win_reads"] += 1
            cov["combos"].add((hl, tile, rmask))
            win = 0
            for k in range(3):
                for w in range(18):
                    col = 16 * tile + w - 1
                    if rmask >> k & 1 and 0 <= col < (4 << hl):
                        key = (m, words[k], col)
                        cov["written_words" if key in mem else "unwritten_words"] += 1
                        win |= mem.get(key, 0) << (128 * (k * 18 + w))
        rsd = 0
        if rs:
            cov["pix_reads"] += 1
            cov["written_words" if rs in mem else "unwritten_words"] += 1
            rsd = mem.get(rs, 0)
        if n + fetch - 1 < nexp:
            exp[n + fetch - 1] = (win, rsd)
    for e in exp:
        if e is None:
            fe.write("0 0 0 0\n")
        else:
            fe.write("%s 1 %x\n" % ("0 0" if e[0] is None else "1 %x" % e[0], e[1]))
    return nexp, cov


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--fetch", type=int, required=True)
    ap.add_argument("--wrlat", type=int, required=True)
    ap.add_argument("--n", type=int, default=20000)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    assert a.fetch >= 1 and a.wrlat >= 1
    os.makedirs(a.out, exist_ok=True)
    cyc, earliest = build(a.n, a.wrlat, random.Random(a.seed))
    with open(os.path.join(a.out, "stim.txt"), "w") as fs, open(os.path.join(a.out, "exp.txt"), "w") as fe:
        nexp, cov = simulate(cyc, a.fetch, a.wrlat, fs, fe)
    combos = len(cov.pop("combos"))
    print("QF_MAPS_GEN cycles %d fetch %d wrlat %d earliest_reads %d hl_tile_rmask_combos %d/64 %s" % (
        nexp, a.fetch, a.wrlat, earliest, combos, " ".join("%s %d" % kv for kv in cov.items())))
    assert combos == 64 and all(cov.values()), "a directed case is not covered"
    with open(os.path.join(a.out, "cfg.txt"), "w") as f:
        f.write("QF_MAPS_CFG fetch %d wr %d\n" % (a.fetch, a.wrlat))


if __name__ == "__main__":
    main()
