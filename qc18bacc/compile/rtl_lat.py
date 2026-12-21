"""The write-back latency D of the RTL (qb_top.sv: item issue -> lane / b2 side of the core), read from its sources: the
RTL is the only producer.  D = 2 + AP + QBA2_LBD + DIST + SK:
  * AP, DIST: the defaults of qb_chip.sv;
  * QBA2_LBD: the `define of hw/rtl/qb_act2.sv, the `else branch of `ifdef QB_ACT_RPL (the chip's file lists do not define
    QB_ACT_RPL; line-buffer read pipeline: address register, two RAM clock edges, fan-out register, selects delayed alike);
  * SK: the skew of the wavefront array, qb_core.sv `QBC_SKEW(cols) = QBC_RG - 1 + (cols - 1) / QBC_CG evaluated for the
    columns qb_top.sv gives it (`QBC_SKEW(8)): the core's outputs are de-skewed to the timing of item + SK.
The other latencies of the model (supply.LAT = QBA2_LAT: a row is usable that many cycles after its last line left the
port; supply.TAIL from AP) do not depend on QBA2_LBD: the line-buffer write lands one cycle after the row-done counters
release the item, and an item reads the RAM one cycle later (qb_act2.sv header).  The benches ($fatal on a mismatch with
the vectors' D, per-tile cycle compare for LAT) are the check that this reader and the RTL agree.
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


def skew():
    rg = _grab("qb_core.sv", r"^`define QBC_RG (\d+)")
    cg = _grab("qb_core.sv", r"^`define QBC_CG (\d+)")
    cols = _grab("qb_top.sv", r"`QBC_SKEW\((\d+)\)")
    return rg - 1 + (cols - 1) // cg


def lat_d():
    lbd = _grab("qb_act2.sv", r"^`else\s*\n`define QBA2_LBD (\d+)")
    dist = _grab("qb_chip.sv", r"^module qb_chip #\(parameter int DIST = (\d+)")
    return 2 + act_pipe() + lbd + dist + skew()


if __name__ == "__main__":
    print(lat_d())
