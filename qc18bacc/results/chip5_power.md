# chip-v5 vector-based (SAIF) power, 4.0 ns (250 MHz)

Routed chip-v5 (RTL 3dbde39, routed dcp md5 040fad9c...), power step from the flow at 07ca730 (merged in main).
SAIF: zero-delay functional simulation of the routed netlist (VCS), steady-state window of 8 images (images 8..16, 26,854 cycles,
3,356.8 cycles per image), every image's class checked, rescaled to 4.0 ns.  Glitch power is not included.

| | W |
|---|---|
| Total | **27.822** |
| Dynamic | 25.149 |
| Static (junction 50.6 C, Vivado default environment) | 2.673 |

Annotation: 99 % of design nets matched (937,912 / 947,734); Vivado confidence High.

| Component | W | | Block | W |
|---|---|---|---|---|
| Block RAM | 9.875 | | b6 | 6.096 |
| CLB logic | 5.872 | | b1 | 3.671 |
| Signals | 5.730 | | b0 | 3.660 |
| Clocks | 2.640 | | b2 | 2.524 |
| DSP | 0.632 | | b3 | 2.445 |
| URAM | 0.401 | | b5 | 2.180 |
| | | | b4 | 2.063 |
| | | | b7 | 1.920 |
| | | | stem / cls / other | 0.587 |

Energy: 250 MHz / 3,356.8 cycles (the power window) = 74.5k img/s -> **0.374 mJ/img** (dynamic only 0.338).
At the bench's steady state (3,345.2 cycles, images 32..63): 74.7k img/s, 0.372 mJ/img.  P3 baseline: 14.9 W, 0.378 mJ/img.

Annotation checks (they bound the annotation gap of this SAIF, not the workload):
- X: 10,799 SAIF names X for more than half the window: 0 real (40 undriven, 46 pins without a net, 10,713 absent from the routed
  netlist); Vivado annotated 28 X nets (message limit lifted), none driven: X error 0 W.
- Unannotated nets: every driven non-constant net with no SAIF name forced to SP 0.5 / 100 % toggle: +0.122 W (444,758 forced,
  434,970 rejected as DSP-internal nets that Vivado models inside the cell, 9,788 accepted).
- Name-model gap (33 nets matched by our model but not by Vivado): +0.059 W estimated from the 33 highest-fanout nets; an estimate,
  not a guaranteed bound.
- Resets: 0 of 2 register-driven reset nets asserted; one LUT-driven synchronous clear in the stem is asserted 31 % (real data).

Change vs chip-v4 (24.846 W at 4.5 ns): +2.976 W = frequency scaling of the whole design +2.791 (chip-v4 dynamic x 4.5/4.0)
+ netlist change +0.031 + static +0.154 (hotter junction).  Energy per image is flat (chip-v4 0.375 mJ/img).

Earlier chips: chip-v3 22.441 W at 5.0 ns (0.377 mJ/img); chip-v4 24.846 W at 4.5 ns (0.375 mJ/img), same flow before 07ca730.
