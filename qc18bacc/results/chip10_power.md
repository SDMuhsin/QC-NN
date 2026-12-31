# chip-v10 and chip-v11 vector-based (SAIF) power, 2.4 ns (416.7 MHz) and 2.3 ns (434.8 MHz)

Both chips are the same RTL (298d8ff, timing round 8), routed at 2.4 ns (chip-v10, routed dcp md5 75ffbb7eb589d7f8dc9c14d80e2b161f)
and 2.3 ns (chip-v11, routed dcp md5 d7c22b69889b38e00ee4969b7a560e59).  Simulation and power step from the committed flow at
822269c, run unmodified.  SAIF: zero-delay functional simulation of each routed netlist (VCS), one steady-state window of 8 images
(26,854 cycles, 3,356.8 cycles per image), rescaled to the routed period.  Glitch power is not included, and each figure comes from
one 8-image window.  "High" is Vivado's own confidence label for the annotation coverage.

Functional result of the routed netlists: both simulations are class-equal to the golden network on all 26 simulated images
(17 of 17 in the window), with no error and the chip testbench passing.  This is also the functional check of the register moves
Vivado's placer made at these periods (output register of 11 / 17 code-memory RAMB36 and 16 P-register bits of 4 DSP48E2 in
chip-v11 moved into fabric, Physopt 32-665).

| | chip-v10, 2.4 ns | chip-v11, 2.3 ns |
|---|---|---|
| Total (W) | **48.618** | **50.928** |
| Dynamic / static (W) | 44.297 / 4.321 | 46.342 / 4.585 |
| Junction (C, Vivado default environment) | 69.8 | 71.9 |
| Design nets matched | 99.2 % (1,140,944 / 1,150,151) | 99.2 % (1,141,420 / 1,150,606) |

| Component (W) | v10 | v11 | | Block (W) | v10 | v11 |
|---|---|---|---|---|---|---|
| Block RAM | 16.458 | 17.174 | | b6 | 10.684 | 11.222 |
| Signals | 10.335 | 10.909 | | b1 | 6.554 | 6.694 |
| CLB logic | 9.691 | 10.114 | | b0 | 6.506 | 6.870 |
| Clocks | 6.071 | 6.328 | | b2 | 4.467 | 4.720 |
| DSP | 1.078 | 1.125 | | b3 | 4.345 | 4.517 |
| URAM | 0.664 | 0.693 | | b5 | 3.759 | 3.921 |
| | | | | b4 | 3.618 | 3.801 |
| | | | | b7 | 3.268 | 3.468 |
| | | | | stem, cls, rc, pgd, rst, top glue | 1.096 | 1.129 |

Energy (headline = the power window, 3,356.8 cycles per image):
- chip-v10: 124.1k img/s -> **0.392 mJ/img** (dynamic only 0.357); at the bench steady state (3,345.2 cycles) 124.6k img/s, 0.390 mJ/img.
- chip-v11: 129.5k img/s -> **0.393 mJ/img** (dynamic only 0.358); at the bench steady state 130.0k img/s, 0.392 mJ/img.

Annotation checks (v10 / v11):
- X: 8,551 / 8,504 SAIF names X for more than half the window.  7 / 9 of them resolve by name to live reset-tree nets (a LUT1
  inverter driving 3-10 FDRE reset pins).  Traced in the routed design and the simulation netlist: optimisation moved each such
  net onto a new hierarchy port; the old port name is undriven in the simulation netlist (hence X) and, in the routed design,
  sits on a net with no driver and no load.  The live nets are driven by synchronizer flops and are not X; no register sees an
  X reset.  The rest are undriven nets without loads, pins without a net, or names with no routed net.  Measured X bound
  +0.002 / +0.001 W.
- Nets Vivado leaves unannotated: 9,207 / 9,186 design nets = 8,075 / 8,051 GND / VCC nets + 92 / 95 nets our name model
  matches but Vivado does not (k-match) + 1,040 nets Vivado counts as design nets and our model as pins inside primitive macros
  (in the forced set).  Forcing every unnamed flat net to SP 0.5 / 100 % toggle adds +0.201 / +0.212 W.
- k-match: the 92 / 95 nets swept 0 % -> 100 % toggle on top of the forced state change the total by 0.564 / 0.615 W
  (a sensitivity, not a band around the headline).
- Resets: no register-driven reset above the check's threshold.  Power 33-332 is printed after 4 of the 5 report_power calls; the
  flow's synchronous set/reset check now names two LUT-driven stem nets at static probability 0.5 (Vivado's default, i.e. not
  annotated); the kmatch0 report, which forces the k-match nets to 0, has no 33-332.

Change vs chip-v9 (44.527 W at 2.6 ns): chip-v10 +4.091 W = frequency x 2.6/2.4 +3.386, netlist +0.285 (signals +0.293, clocks
+0.122, CLB -0.131; Block RAM, URAM and DSP scale exactly; different RTL and route), static +0.420 (hotter junction).
chip-v11 vs chip-v10: +2.310 W = frequency x 2.4/2.3 +1.926, netlist +0.119 (same RTL, different route), static +0.264.
Energy per image stays flat: chip-v3 0.377 mJ/img at 5.0 ns ... chip-v8 0.390, chip-v9 0.389, chip-v10 0.392, chip-v11 0.393.
