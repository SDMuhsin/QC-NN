"""Bit formats of the chip's host port and memories: one place, packing and unpacking side by side.

Host port (128-b data): one write = (sel, addr, data).
    sel 0 LAYER  addr[4:0] = pass;  data = descriptor (Desc below)
    sel 1 WGT    addr[14:0] = word; data[71:0]: code of block j = 3 kh + kw at [8j+7 : 8j]; word of (pass, r, g) at
                 wbase + r * G + g; a 1x1 conv has its code in slot j = 4 (the centre tap), the others 0
    sel 2 PAR    addr[11:0] = {word[9:0], slice[1:0]}; data[111:0] = channels 2 slice (at [55:0]) and 2 slice + 1 (at
                 [111:56]) of the 448-b word of (pass, r) at pbase + r; channel entry = {gm[17:0], gs[5:0], h[31:0]}
    sel 3 FCW    addr[12:0] = {g[5:0], k[6:0]}; data[63:0]: W8[k][8g + i] at [8i+7 : 8i] (int8)
    sel 4 FCB    addr[6:0] = k; data[47:0] = B[k]
    sel 5 IMG    addr[9:0] = {y[4:0], x[4:0]}; data[127:0] = pixel (y, x), channel c at [16c+15 : 16c];
                 written to map R, word y (channel group 0), pixel column x
All signed fields are two's complement.  Map ids: 0 X, 1 A2, 2 R.  A map word = one pixel x 8 channels, channel 8g + i
of group g at [16i +: 16].
"""
from dataclasses import dataclass, fields

from fp16acc import arith

LAYER, WGT, PAR, FCW, FCB, IMG = range(6)
ADDR_W = {LAYER: 5, WGT: 15, PAR: 12, FCW: 13, FCB: 7, IMG: 10}
DATA_W = {LAYER: 49, WGT: 72, PAR: 112, FCW: 64, FCB: 48, IMG: 128}

MAPS = {"X": 0, "A2": 1, "R": 2}
NMAP, NWORD, NCOL, NCH = 3, 256, 32, 8          # map memory: 3 maps x 256 words x 32 pixel columns x 8 binary16
GMW, GSW, HW = 18, 6, 32                        # lane parameter fields
PAR_ENTRY = GMW + GSW + HW                      # 56 b per channel
PAR_SLICES = 4                                  # 448-b parameter word = 4 host slices of 2 channels
BW = 48                                         # FC bias width
HEAD_G, HEAD_HW = 64, 4                         # head input: map X, 512 channels x 4 x 4, word of (g, y) = 4 g + y
NCLS = 100


def mask(n):
    return (1 << n) - 1


def signed(v, n):
    """n-bit two's complement field -> Python int."""
    v &= mask(n)
    return v - (1 << n) if v >> (n - 1) else v


def field(v, n, sgn=False):
    """Python int -> n-bit field, asserting the value fits."""
    lo, hi = (-(1 << (n - 1)), 1 << (n - 1)) if sgn else (0, 1 << n)
    assert lo <= v < hi, f"{v} does not fit {n} b {'signed' if sgn else 'unsigned'}"
    return v & mask(n)


def host(sel, addr, data):
    """One host write, every field asserted against the port format."""
    assert 0 <= addr < 1 << ADDR_W[sel] and 0 <= data < 1 << DATA_W[sel], (sel, addr, data)
    return sel, addr, data


@dataclass(frozen=True)
class Desc:
    """Layer descriptor: [14:0] wbase, [24:15] pbase, [30:25] G-1, [36:31] R-1, [38:37] HL (input H = W = 4 << HL),
    [39] stride2, [41:40] src, [43:42] dst, [45:44] res, [46] res_en, [47] relu, [48] last.
    G = Cin_pad / 8 (chunks), R = Cout / 8 (block rows)."""
    wbase: int
    pbase: int
    G: int
    R: int
    hl: int
    stride2: int
    src: int
    dst: int
    res: int
    res_en: int
    relu: int
    last: int

    @property
    def H(self):
        return 4 << self.hl


_DESC = (("wbase", 15, 0), ("pbase", 10, 0), ("G", 6, 1), ("R", 6, 1), ("hl", 2, 0), ("stride2", 1, 0),
         ("src", 2, 0), ("dst", 2, 0), ("res", 2, 0), ("res_en", 1, 0), ("relu", 1, 0), ("last", 1, 0))
assert [f.name for f in fields(Desc)] == [n for n, _, _ in _DESC]


def pack_desc(d):
    v, at = 0, 0
    for name, n, off in _DESC:
        v |= field(getattr(d, name) - off, n) << at
        at += n
    assert at == DATA_W[LAYER]
    return v


def unpack_desc(v):
    out, at = {}, 0
    for name, n, off in _DESC:
        out[name] = ((v >> at) & mask(n)) + off
        at += n
    return Desc(**out)


def pack_codes(codes):
    """9 block codes (slot j = 3 kh + kw) -> 72-b weight word."""
    assert len(codes) == 9
    return sum(field(int(c), 8) << 8 * j for j, c in enumerate(codes))


def unpack_codes(w):
    return [(w >> 8 * j) & 0xFF for j in range(9)]


def pack_par(gm, gs, h):
    """One channel -> 56-b entry {gm[17:0], gs[5:0], h[31:0]} (gs 0..GS_MAX, |gm| in [2^16, 2^17))."""
    assert arith.GM_LO <= abs(gm) < arith.GM_HI and 0 <= gs <= arith.GS_MAX, (gm, gs)
    return field(gm, GMW, True) << (GSW + HW) | field(gs, GSW) << HW | field(h, HW, True)


def unpack_par(e):
    return signed(e >> (GSW + HW), GMW), (e >> HW) & mask(GSW), signed(e, HW)


def pack_pixel(ch):
    """8 binary16 patterns -> 128-b map word / image datum (channel i at [16i +: 16])."""
    assert len(ch) == NCH
    return sum(field(int(c), 16) << 16 * i for i, c in enumerate(ch))


def unpack_pixel(v):
    return [(v >> 16 * i) & 0xFFFF for i in range(NCH)]
