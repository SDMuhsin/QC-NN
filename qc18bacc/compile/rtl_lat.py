"""The write-back latency D of the RTL (qb_top.sv: item issue -> core ctl), read from its sources: the RTL is the only
producer.  D = 2 + AP + QBA2_LBD + DIST with QBA2_LBD the `define of hw/rtl/qb_act2.sv (line-buffer read pipeline: address
register, two RAM clock edges, fan-out register, selects delayed alike) and DIST, AP the defaults of qb_chip.sv.  The
other latencies of the model (supply.LAT = QBA2_LAT: a row is usable that many cycles after its last line left the port;
supply.TAIL from AP) do not depend on QBA2_LBD: the line-buffer write lands one cycle after the row-done counters release
the item, and an item reads the RAM one cycle later (qb_act2.sv header).  The benches ($fatal on a mismatch with the
vectors' D, per-tile cycle compare for LAT) are the check that this reader and the RTL agree.
    python3 -m qc18bacc.compile.rtl_lat
"""
import os
import re

RTL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "hw", "rtl")


def _grab(fname, pat):
    with open(os.path.join(RTL, fname)) as fh:
        m = re.search(pat, fh.read(), re.M)
    if not m:
        raise RuntimeError(f"{fname}: no match for {pat}")
    return int(m.group(1))


def act_pipe():
    return _grab("qb_chip.sv", r"parameter int AP = (\d+)")


def row_lat():
    return _grab("qb_act2.sv", r"^`define QBA2_LAT (\d+)")


def lat_d():
    lbd = _grab("qb_act2.sv", r"^`define QBA2_LBD (\d+)")
    dist = _grab("qb_chip.sv", r"^module qb_chip #\(parameter int DIST = (\d+)")
    return 2 + act_pipe() + lbd + dist


if __name__ == "__main__":
    print(lat_d())
