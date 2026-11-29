#!/usr/bin/env python3
"""Pin-only abstract LEF of a block with no reference abstract (the regression block blocks/rgr): the top module's ports
of a DC netlist, inputs on the west edge, outputs on the east edge, each a <w> x <d> um rectangle on the horizontal
routing layer <layer> touching the die edge, centred on that layer's track y = <offset> + k <pitch>, <step> tracks
apart, the column centred on the die.  floorplan/abstract_pins.py turns it into the floorplan pin DEF (the same path as
the column's reference abstract, blocks/col).
Opt-in abutment (the act block blocks/act): <ref.lef> <bus> <dy> place every output <bus>[b] on the east edge facing the
west-edge pin <bus>[b] of the neighbour's abstract <ref.lef> (its layer and rectangle, x mirrored onto this die's east
edge, y + <dy>); the two bit sets must be equal and every pin inside the die.  Every other port, input or output, is then
on the west edge (one column as above).
usage: edge_pins.py <netlist.v> <top> <die_w> <die_h> <layer> <pitch> <offset> <w> <d> <step> <out.lef> [<ref.lef> <bus> <dy>]"""
import re
import sys
if len(sys.argv) not in (12, 15):
    sys.exit(__doc__)
nl, top, out = sys.argv[1], sys.argv[2], sys.argv[11]
dw, dh, pitch, off, w, dep = map(float, (sys.argv[3], sys.argv[4], sys.argv[6], sys.argv[7], sys.argv[8], sys.argv[9]))
layer, step = sys.argv[5], int(sys.argv[10])
text = open(nl).read()
m = re.search(r'\bmodule\s+%s\b(.*?)\bendmodule\b' % re.escape(top), text, re.S)
if not m:
    sys.exit('edge_pins: no module %s in %s' % (top, nl))
ports = {'INPUT': [], 'OUTPUT': []}
for d, msb, lsb, names in re.findall(r'\b(input|output)\s+(?:\[(\d+):(\d+)\]\s*)?([^;]+);', m.group(1)):
    for n in (x.strip() for x in names.split(',')):
        # both bus directions: [7:0] and [0:7] (R102: range(lsb, msb + 1) was empty for an ascending bus, no pins)
        if msb == '':
            ports[d.upper()].append(n)
        else:
            lo, hi = sorted((int(msb), int(lsb)))
            ports[d.upper()].extend('%s[%d]' % (n, i) for i in range(lo, hi + 1))
if not ports['INPUT'] or not ports['OUTPUT']:
    sys.exit('edge_pins: %s has %d inputs, %d outputs' % (top, len(ports['INPUT']), len(ports['OUTPUT'])))
# sides: [(direction, x0, x1, ports)] of the edge columns; abut: [(port, layer, x0, y0, x1, y1)] of the abutted pins
abut = []
if len(sys.argv) == 15:
    ref, bus, dy = sys.argv[12], sys.argv[13], float(sys.argv[14])
    rx = re.compile(r'%s\[(\d+)\]$' % re.escape(bus))
    rp, cur, rl = {}, None, None
    for line in open(ref):
        s = line.split()
        if not s: continue
        if s[0] == 'PIN': cur = s[1] if rx.match(s[1]) else None; rl = None; continue
        if cur is None: continue
        if s[0] == 'LAYER': rl = s[1]
        elif s[0] == 'RECT' and cur not in rp: rp[cur] = (rl, *map(float, s[1:5]))
        elif s[0] == 'END' and len(s) > 1 and s[1] == cur: cur = None
    mine = [p for p in ports['OUTPUT'] if rx.match(p)]
    if not mine or set(mine) != set(rp):
        sys.exit('edge_pins: %d outputs %s[*] of %s, %d pins %s[*] in %s (want the same bits)' % (len(mine), bus, top, len(rp), bus, ref))
    for p in mine:
        l, x0, y0, x1, y1 = rp[p]
        if x0 != 0.0 or not (0.0 <= y0 + dy and y1 + dy <= dh and x1 - x0 <= dw):
            sys.exit('edge_pins: %s of %s at x %g .. %g y %g .. %g + %g: not on its west edge or off the %g x %g die' % (p, ref, x0, x1, y0, y1, dy, dw, dh))
        abut.append((p, l, dw - (x1 - x0), y0 + dy, dw, y1 + dy))
    rest = [('INPUT', p) for p in ports['INPUT']] + [('OUTPUT', p) for p in ports['OUTPUT'] if not rx.match(p)]
    sides = [(rest, 0.0, dep)]
else:
    sides = [([('INPUT', p) for p in ports['INPUT']], 0.0, dep), ([('OUTPUT', p) for p in ports['OUTPUT']], dw - dep, dw)]
ntrk = int((dh - off) / pitch) + 1
pin = '  PIN %s\n    DIRECTION %s ;\n    USE %s ;\n    PORT\n      LAYER %s ;\n        RECT %.3f %.3f %.3f %.3f ;\n    END\n  END %s\n'
with open(out, 'w') as o:
    o.write('VERSION 5.8 ;\nBUSBITCHARS "[]" ;\nDIVIDERCHAR "/" ;\nUNITS\n  DATABASE MICRONS 1000 ;\nEND UNITS\n')
    o.write('MACRO %s\n  CLASS BLOCK ;\n  ORIGIN 0 0 ;\n  SIZE %.3f BY %.3f ;\n' % (top, dw, dh))
    for ps, x0, x1 in sides:
        k0 = (ntrk - (len(ps) - 1) * step) // 2
        if k0 < 1:
            ds = sorted({d for d, p in ps})
            sys.exit('edge_pins: %d %s pins, %d tracks apart, do not fit %d tracks' % (len(ps), ds[0] if len(ds) == 1 else 'west-edge', step, ntrk))
        for i, (d, p) in enumerate(ps):
            y = off + (k0 + i * step) * pitch
            o.write(pin % (p, d, 'CLOCK' if p == 'clk' else 'SIGNAL', layer, x0, y - w / 2, x1, y + w / 2, p))
    for p, l, x0, y0, x1, y1 in abut:
        o.write(pin % (p, 'OUTPUT', 'SIGNAL', l, x0, y0, x1, y1, p))
    o.write('END %s\nEND LIBRARY\n' % top)
if abut:
    sys.stderr.write('edge_pins: %s %d ports (west) on %s every %g um, %d outputs (east) abutting %s y %+g, layers %s -> %s\n'
                     % (top, len(sides[0][0]), layer, step * pitch, len(abut), sys.argv[12], float(sys.argv[14]),
                        sorted({a[1] for a in abut}), out))
else:
    sys.stderr.write('edge_pins: %s %d inputs (west) %d outputs (east) on %s every %g um -> %s\n'
                     % (top, len(ports['INPUT']), len(ports['OUTPUT']), layer, step * pitch, out))
