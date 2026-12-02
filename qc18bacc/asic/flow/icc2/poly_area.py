#!/usr/bin/env python3
"""Per-master poly area table of the kit standard-cell GDS (R134; the one producer, run by flow/icc2/common.tcl
qb_poly_table on the build host, klayout Python module of QC_TOOLS kl_py on sys.path).

Poly = the DRC deck's ALL_POLY = POi OR DPO (deck layer map: POi = 17;0, 17;2-50, 17;52-160, 17;166-255; DPO = 17;1;
not 17;51 = mVTLi, not 17;161-165 = mask-making layers), the layer of rule PO.DN.1 (AREA(ALL_POLY) / AREA(CHIP)).
Area of a master = merged area of its ALL_POLY shapes, its sub-cells included (um2).  Summed over the placed instances
of a block it equals Calibre's flat ALL_POLY area of the cell layer (R134 [M]: act a134 / column r134, no poly overlap
between instances); the Calibre dummy poly of the fill step is not in it.

    poly_area.py <cell.gds> <out> <run> <commit> <step>

<out> (written whole or not at all):
    QB_POLY_AREA run <run> commit <commit> step <step> kit cell_gds md5 <md5 of cell.gds> layer 17 cells <n>
    <cell> <area um2>          one line per cell of the GDS, sorted by name
The stamp names the kit file by its role only (common/env.sh qb_kit_files), never by path or name.
"""
import hashlib
import os
import sys

import klayout.db as kdb


def all_poly(dt):
    return dt == 1 or dt == 0 or 2 <= dt <= 50 or 52 <= dt <= 160 or 166 <= dt <= 255


def main():
    gds, out, run, commit, step = sys.argv[1:6]
    with open(gds, 'rb') as f:
        md5 = hashlib.md5(f.read()).hexdigest()
    ly = kdb.Layout()
    ly.read(gds)
    lis = [li for li in ly.layer_indexes() if ly.get_info(li).layer == 17 and all_poly(ly.get_info(li).datatype)]
    if not lis:
        sys.exit('POLY_AREA FAIL: no ALL_POLY layer (17;0-50,52-160,166-255) in the cell GDS')
    rows = []
    for c in ly.each_cell():
        r = kdb.Region()
        for li in lis:
            r.insert(c.begin_shapes_rec(li))
        rows.append((c.name, r.merged().area() * ly.dbu * ly.dbu))
    rows.sort()
    tmp = '%s.tmp%d' % (out, os.getpid())
    with open(tmp, 'w') as f:
        f.write('QB_POLY_AREA run %s commit %s step %s kit cell_gds md5 %s layer 17 cells %d\n'
                % (run, commit, step, md5, len(rows)))
        for n, a in rows:
            f.write('%s %.6f\n' % (n, a))
    os.replace(tmp, out)


if __name__ == '__main__':
    main()
