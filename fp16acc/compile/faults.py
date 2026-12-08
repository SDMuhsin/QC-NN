"""Seeded-fault hooks of the selftest: each fault is ONE line in the production code, guarded by on(name).

The selftest switches a fault on with inject(name) and requires the machine to disagree with the golden model; nothing
else ever activates one.  A fault seeded in the program image or the schedule shows that the machine checks that
format; one seeded in the machine shows that the comparison sees that semantics.
"""
from contextlib import contextmanager

NAMES = {
    "wgt_rg_swap": "schedule: weight word address wbase + g * R + r instead of wbase + r * G + g",
    "tap_transpose": "program: code of tap (kh, kw) packed into slot 3 kw + kh",
    "stride2_odd_rows": "schedule: stride-2 passes take the odd input rows",
    "window_col_shift": "machine: window column w = map column 16 t + w (not 16 t + w - 1)",
    "residual_map": "schedule: residual read from the source map instead of D.res",
    "par_slice_reversed": "machine: PAR host slice s stored as slice 3 - s",
    "mask_to_clamp": "machine: window columns outside the map clamped to 0 .. W-1 instead of forced to +0",
    "first_drain": "schedule: group 0 of a pass drains (8.1 suppression removed; drains its own coordinates)",
}
_active = set()


def on(name):
    return name in _active


@contextmanager
def inject(name):
    assert name in NAMES and not _active
    _active.add(name)
    try:
        yield
    finally:
        _active.discard(name)
