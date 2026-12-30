# chip-v9 vector-based (SAIF) power, 2.6 ns (384.6 MHz)

Routed chip-v9 (RTL a2cafc6 = chip-v8 RTL, tag chip-v9; routed dcp md5 1bae94219d3a968b7a29ef1044c7a00f), simulation and power
step from the committed flow at 9f681ae, run unmodified.
SAIF: zero-delay functional simulation of the routed netlist (VCS), one steady-state window of 8 images (26,854 cycles,
3,356.8 cycles per image; all 26 simulated images class-equal to the golden network), rescaled to 2.6 ns.
Glitch power is not included, and the figure comes from one 8-image window (no spread across windows measured).
"High" is Vivado's own confidence label for the annotation coverage, not a statement about glitch power or workload.

| | W |
|---|---|
| Total | **44.527** |
| Dynamic | 40.627 |
| Static (junction 66.0 C, Vivado default environment) | 3.901 |

Annotation: 99.2 % of design nets matched (1,126,718 / 1,135,871); Vivado confidence High.

| Component | W | | Block | W |
|---|---|---|---|---|
| Block RAM | 15.192 | | b6 | 9.847 |
| Signals | 9.270 | | b1 | 5.941 |
| CLB logic | 9.066 | | b0 | 5.902 |
| Clocks | 5.491 | | b2 | 4.166 |
| DSP | 0.995 | | b3 | 3.987 |
| URAM | 0.613 | | b5 | 3.423 |
| | | | b4 | 3.345 |
| | | | b7 | 3.026 |
| | | | stem 0.677, cls 0.174, rc 0.058, pgd 0.057, rst 0.007, top-level glue 0.017 | 0.990 |

Energy: 384.6 MHz / 3,356.8 cycles (the power window, images 8..16) = 114.6k img/s -> **0.389 mJ/img** (dynamic only 0.355).
At the whole-network bench's steady state (3,345.2 cycles, 64 images): 115.0k img/s, 0.387 mJ/img.  P3 baseline: 14.9 W, 0.378 mJ/img.

Annotation checks (they bound the annotation gap of this SAIF, not the workload):
- X: 9,202 SAIF names X for more than half the window; none is a driven design net (243 undriven nets without loads and 42 pins
  without a net by leaf-level queries on the routed netlist; 8,917 names with no routed net, which carry no power in Vivado).
  Vivado annotated 24 nets as X (message limit lifted); all are undriven without loads: X error 0 W.
- Nets Vivado leaves unannotated: 1,135,871 - 1,126,718 = 9,153 design nets, made of 8,086 GND / VCC nets (no switching), 30 nets
  our name model matches but Vivado does not (k-match below) and 1,037 nets that Vivado counts as design nets while our model counts
  them as pins inside primitive macros.  Every driven non-constant flat net with no SAIF name (443,794, incl. those 1,037) is forced
  to SP 0.5 / 100 % toggle: Vivado rejects 434,670 as nets it models inside DSP / RAM cells and accepts 9,124; the total rises by
  +0.183 W (44.710 W).  Activity inside hard blocks is Vivado's cell model and is not bounded here.
- k-match: the 30 highest-fanout driven nets matched by our model but not by Vivado, swept from 0 % to 100 % toggle on top of the
  forced state above (44.649 -> 44.819 W), change the total by 0.170 W; a sensitivity, not a band around the headline.
- Resets: no register-driven reset net exceeds the check's 256-pin threshold.  Vivado prints Power 33-332 once per report_power
  call (4 calls); the flow's synchronous set/reset check finds the stem's 267-pin LUT-driven synchronous clear asserted 30.8 % of
  the window (real data; the same net and fraction as on chip-v4 to v8, where it was traced as the trigger of this warning).

Change vs chip-v8 (41.490 W at 2.8 ns, same RTL): +3.037 W = frequency scaling +2.913 (chip-v8 dynamic x 2.8/2.6) + netlist change
-0.153 (residual after scaling: signals -0.166, clocks +0.013; Block RAM, CLB, DSP and URAM scale exactly with frequency) + static
+0.278 (hotter junction).  Same RTL, different placement and routing.  Energy per image is flat vs chip-v8 (0.390 mJ/img).

Earlier chips: chip-v3 22.441 W at 5.0 ns (0.377 mJ/img); chip-v4 24.846 W at 4.5 ns (0.375); chip-v5 27.822 W at 4.0 ns (0.374);
chip-v6 32.245 W at 3.5 ns (0.379); chip-v7 36.638 W at 3.1 ns (0.381); chip-v8 41.490 W at 2.8 ns (0.390).
