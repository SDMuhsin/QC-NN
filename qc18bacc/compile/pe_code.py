"""The 129 legal QC block states and their 10-b PE codes, in plain Python: program.py builds its numpy tables from
them, and the fp16acc PE bench generator (fp16acc/hw/tb/gen.py) imports them on hosts without numpy / torch.

STATES[code] (code = the 8-b block code): () (empty), ((s, t),) or ((s1, t1), (s2, t2)) with shifts s < B, s1 < s2 and
t = +-1.  DEC[code] = the 10-b PE code {k1[2:0], t1[1:0], k2[2:0], t2[1:0]} (trit 01 = +1, 11 = -1, 00 = 0), -1 for the
illegal codes 129..255.
"""
B = 8                     # QC block size
TRIT = {0: 0, 1: 1, -1: 3}


def _states():
    st = [()]
    st += [((s, t),) for s in range(B) for t in (1, -1)]
    st += [((s1, t1), (s2, t2)) for s1 in range(B) for s2 in range(s1 + 1, B) for t1 in (1, -1) for t2 in (1, -1)]
    return st


STATES = _states()
assert len(STATES) == 129


def pe_code(st):
    """10-b PE code of a state (unused term slots: (0, 0))."""
    (k1, t1), (k2, t2) = list(st) + [(0, 0)] * (2 - len(st))
    return (k1 << 7) | (TRIT[t1] << 5) | (k2 << 2) | TRIT[t2]


DEC = [pe_code(st) for st in STATES] + [-1] * (256 - len(STATES))
