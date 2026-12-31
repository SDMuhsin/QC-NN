# chip-v12 vector-based (SAIF) power, 2.2 ns (454.5 MHz)

chip-v12 = RTL 298d8ff (same as chip-v10 / v11) routed at 2.2 ns (routed dcp md5 ee0e83bd816e0e49e10a46f7bef35faa).  Simulation and
power step from the committed flow at 822269c, run unmodified (method and wording as in chip10_power.md).  Zero-delay functional
simulation of the routed netlist, one steady-state window of 8 images (26,854 cycles, 3,356.8 cycles per image); glitch power not
included; "High" is Vivado's label for annotation coverage.

Functional result of the routed netlist: class-equal to the golden network on all 26 simulated images (17 of 17 in the window), no
error, chip testbench PASS.

| | W |
|---|---|
| Total | **53.039** |
| Dynamic / static | 48.195 / 4.844 (junction 73.8 C, Vivado default environment) |

Design nets matched 99.2 % (1,140,361 / 1,149,573); confidence High.

| Component | W | | Block | W |
|---|---|---|---|---|
| Block RAM | 17.954 | | b6 | 11.689 |
| Signals | 11.190 | | b0 | 7.066 |
| CLB logic | 10.557 | | b1 | 6.951 |
| Clocks | 6.595 | | b2 | 4.878 |
| DSP | 1.176 | | b3 | 4.725 |
| URAM | 0.724 | | b5 | 4.089 |
| | | | b4 | 4.001 |
| | | | b7 | 3.576 |
| | | | stem, cls, pgd, rc, rst, top glue | 1.220 |

Energy: 454.5 MHz / 3,356.8 cycles (window) = 135.4k img/s -> **0.392 mJ/img** (dynamic only 0.356); at the bench steady state
(3,345.2 cycles) 135.9k img/s, 0.390 mJ/img.

Annotation checks:
- X: 8,481 SAIF names X for more than half the window.  Vivado applies SAIF activity only to names that match a net of the routed
  design; 7,721 names match none (7,564 of them sit under a cell that still exists, i.e. nets optimisation removed or renamed) and
  add no power by themselves.  A real net that carries the logic under another name has no SAIF name and is in the forced set
  below.  572 names are undriven nets without loads and 183 are pins without a net.  5 names resolve to live reset-tree nets
  (a LUT1 inverter driving 8-10 FDRE reset pins, fed by a reset-synchronizer flop): traced in the routed design and the
  simulation netlist, each is a hierarchy port that optimisation replaced by a new port; the old port name is undriven in the
  simulation netlist (hence X) and, in the routed design, sits on a net with no driver and no load, while the live net is routed
  through the new port.  Applying X to those 5 nets is bounded at +0.001 W.
- Nets Vivado leaves unannotated: 9,212 = 8,083 GND / VCC + 89 k-match + 1,040 nets Vivado counts as design nets and our model as
  pins inside primitive macros.  Forcing every driven non-constant flat net without a SAIF name to SP 0.5 / 100 % toggle adds
  +0.224 W (Vivado accepts 9,132 of the 443,802 forced nets; the rest it models inside hard blocks).
- k-match: 89 nets swept 0 % -> 100 % toggle on top of the forced state change the total by 0.589 W (a sensitivity).
- Resets: no register-driven reset above the check's threshold; Power 33-332 after 4 of 5 report_power calls (not after kmatch0);
  the synchronous set/reset check names one stem net at static probability 0.5 (Vivado's default, i.e. not annotated).

Change vs chip-v11 (50.928 W at 2.3 ns, same RTL): +2.111 W = frequency x 2.3/2.2 +2.106, netlist -0.253 (signals -0.215, clocks
-0.021, CLB -0.017; Block RAM, URAM and DSP scale exactly; different route), static +0.259 (hotter junction).
Energy per image: chip-v9 0.389, chip-v10 0.392, chip-v11 0.393, chip-v12 0.392 mJ/img.
