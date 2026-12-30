#!/usr/bin/env python3
"""Write SAIF.names, every net name of a scaled SAIF inside the strip path (one per line, the naming of saif_scale.py), for the power
step (saif_check.tcl runs it when SAIF.names is missing): the design nets with no segment of these names are not annotated.

    python3 saif_names.py SAIF [--strip tb_chip/dut]

Prints one line RD_SAIF_NAMES <count> <file>.
"""
import argparse
import os

from saif_scale import names_text


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("saif")
    ap.add_argument("--strip", default="tb_chip/dut")
    a = ap.parse_args()
    with open(a.saif) as f:
        text = names_text(f.read().split("\n"), [p for p in a.strip.split("/") if p])
    out = a.saif + ".names"
    with open(out + ".tmp", "w") as f:
        f.write(text)
    os.replace(out + ".tmp", out)
    print(f"RD_SAIF_NAMES {text.count(chr(10))} {out}")


if __name__ == "__main__":
    main()
