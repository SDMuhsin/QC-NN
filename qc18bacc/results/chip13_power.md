# chip-v13 vector-based (SAIF) power, 2.15 ns (465.1 MHz)

chip-v13 = RTL e663251 (timing rounds 9 + 10) routed at 2.15 ns (routed dcp md5 edca8064...; see chip13_route.md).  Simulation and
power step from the committed flow at 822269c, run unmodified (method and wording as in chip10_power.md).  Zero-delay functional
simulation of the routed netlist, one steady-state window of 8 images (26,854 cycles, 3,356.8 cycles per image); glitch power not
included; "High" is Vivado's label for annotation coverage.

Functional result of the routed netlist: class-equal to the golden network on all 26 simulated images (17 of 17 in the window), no
error, chip testbench PASS.

| | W |
|---|---|
| Total | **54.575** |
| Dynamic / static | 49.531 / 5.044 (junction 75.2 C, Vivado default environment) |

Design nets matched 99.2 % (1,140,708 / 1,150,054); confidence High.

| Component | W | | Block | W |
|---|---|---|---|---|
| Block RAM | 18.372 | | b6 | 11.996 |
| Signals | 11.572 | | b0 | 7.181 |
| CLB logic | 10.772 | | b1 | 7.148 |
| Clocks | 6.818 | | b2 | 5.066 |
| DSP | 1.256 | | b3 | 4.863 |
| URAM | 0.741 | | b5 | 4.215 |
| | | | b4 | 4.050 |
| | | | b7 | 3.673 |
| | | | stem, cls, pgd, rc, rst, top glue | 1.339 |

The last row is stem 0.844, cls 0.248, pgd 0.074, rc 0.027, rst 0.014, and 0.132 W not assigned to any block (the dynamic total
minus the sum of the blocks).  chip-v12 gives only the aggregate (1.220 W), so no per-item comparison is made.

Energy: 465.1 MHz / 3,356.8 cycles (window) = 138.6k img/s -> **0.394 mJ/img** (dynamic only 0.357); at the bench steady state
(3,345.2 cycles) 139.0k img/s, 0.393 mJ/img.

Annotation checks:
- X: 7,940 SAIF names X for more than half the window.  7,132 match no net of the routed design (6,975 under a cell that still
  exists, 157 under a removed cell) and add no power by themselves; they were not traced one by one.  561 are undriven nets
  without loads and 244 are pins without a net.  3 names resolve to live reset-tree nets (a LUT1 inverter driving 10, 10 and 5
  FDRE reset pins, fed by a reset-synchronizer flop).  The committed read-only query (xq_pinnet.tcl, diag-x7 0c5b157) traced each
  one.  In the simulation netlist the old hierarchy port is never assigned (hence X) and the logic goes through a new port
  (lopt_82, lopt_168, lopt_121).  In the routed design the old port's net has no driver and no load.  The live nets are annotated
  with zero toggles, since reset is not asserted in the window.  Applying X to the 3 names is bounded at +0.000 W.
- Nets Vivado leaves unannotated: 9,346 = 8,118 GND / VCC + 112 k-match + 1,116 nets Vivado counts as design nets and our model as
  pins inside primitive macros.  Forcing every driven non-constant flat net without a SAIF name to SP 0.5 / 100 % toggle adds
  +0.234 W.  Vivado accepts 9,251 of the 469,213 forced nets and models the rest inside hard blocks.
- k-match: the 112 nets swept 0 % -> 100 % toggle change the total by 0.698 W (a sensitivity).  The 0 % sweep point (54.664 W) is
  not the headline state, so measured from the headline 54.575 W the 100 % point is +0.787 W.
- Resets (not verified): the register-driven reset check found 0 candidate nets, so it tests nothing for this netlist.  Vivado
  reports Power 33-332 after 4 report_power calls.  The synchronous set/reset check names one stem net at static probability 0.5.
  The SAIF has activity for that name, but Vivado did not apply it.  Reset and sync set/reset activity is an open limitation of
  this estimate.

Change vs chip-v12 (53.039 W at 2.2 ns): +1.536 W, made of three parts:
- frequency x 2.2/2.15: +1.121.  Block RAM and URAM scale exactly.
- netlist: +0.214.  Signals +0.122, clocks +0.070, DSP +0.053 (32 more DSP48E2 for the classifier products), CLB -0.031.
- static: +0.200 (hotter junction).

Energy per image: chip-v9 0.389, chip-v10 0.392, chip-v11 0.393, chip-v12 0.392, chip-v13 0.394 mJ/img.
