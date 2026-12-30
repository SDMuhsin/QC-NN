# chip-v8 vector-based (SAIF) power, 2.8 ns (357.1 MHz)

Routed chip-v8 (RTL a2cafc6, tag chip-v8; routed dcp md5 2c699f33eb3d45f2e6f7203a89ce4d36), simulation and power step from the
committed flow at 714628c, run unmodified.
SAIF: zero-delay functional simulation of the routed netlist (VCS), one steady-state window of 8 images (26,854 cycles,
3,356.8 cycles per image; all 26 simulated images class-equal to the golden network), rescaled to 2.8 ns.
Glitch power is not included, and the figure comes from one 8-image window (no spread across windows measured).
"High" is Vivado's own confidence label for the annotation coverage, not a statement about glitch power or workload.

| | W |
|---|---|
| Total | **41.490** |
| Dynamic | 37.867 |
| Static (junction 63.2 C, Vivado default environment) | 3.623 |

Annotation: 99.2 % of design nets matched (1,127,021 / 1,136,169); Vivado confidence High.

| Component | W | | Block | W |
|---|---|---|---|---|
| Block RAM | 14.107 | | b6 | 9.143 |
| Signals | 8.762 | | b0 | 5.570 |
| CLB logic | 8.418 | | b1 | 5.559 |
| Clocks | 5.087 | | b2 | 3.836 |
| DSP | 0.924 | | b3 | 3.711 |
| URAM | 0.569 | | b5 | 3.179 |
| | | | b4 | 3.153 |
| | | | b7 | 2.789 |
| | | | stem 0.637, cls 0.161, rc 0.054, pgd 0.053, rst 0.007, top-level glue 0.015 | 0.927 |

Energy: 357.1 MHz / 3,356.8 cycles (the power window) = 106.4k img/s -> **0.390 mJ/img** (dynamic only 0.356).
At the bench's steady state (3,345.2 cycles): 106.8k img/s, 0.389 mJ/img.  P3 baseline: 14.9 W, 0.378 mJ/img.

Annotation checks (they bound the annotation gap of this SAIF, not the workload):
- X: 9,271 SAIF names X for more than half the window; none is a driven design net: 312 are undriven nets without loads and
  42 pins without a net (leaf-level driver / load queries on the routed netlist), 8,917 names have no net in the routed netlist
  (name lookup).  A name with no routed net carries no power in Vivado; if such a name were a live net under another name, that
  net is unannotated and is covered by the unannotated-net bound below.  Vivado annotated 19 nets as X (message limit lifted,
  299 messages); all 19 are undriven without loads: X error 0 W.
- Unannotated nets: every driven non-constant net with no SAIF name forced to SP 0.5 / 100 % toggle: +0.168 W (443,794 forced,
  434,670 rejected as nets that Vivado models inside DSP / RAM cells, 9,124 accepted).  Activity inside hard blocks is Vivado's
  cell model, not bounded here.
- Name-model gap: the 63 highest-fanout nets matched by our model but not by Vivado, swept from 0 % to 100 % toggle on top of the
  forced-unannotated state, change the total by 0.307 W; a sensitivity estimate, not a guaranteed bound.
- Resets: no register-driven reset net exceeds the check's 256-pin threshold (resets fan out from replicas of <= 48 loads).
  Vivado prints Power 33-332 (high-fanout reset asserted) once per report_power call (4 calls).  The flow's synchronous set/reset
  check finds one high-fanout LUT-driven synchronous clear in the stem (267 pins) asserted 30.8 % of the window; that is real data
  (the same stem clear and the same 30.8 % as on chip-v4 to v7, where it was traced as the trigger of this warning).

Change vs chip-v7 (36.638 W at 3.1 ns): +4.852 W = frequency scaling +3.579 (chip-v7 dynamic x 3.1/2.8) + netlist change +0.884
+ static +0.389 (hotter junction).  The netlist change is clocks +0.619 W, signals +0.251 W and CLB logic +0.015 W after scaling:
timing round 6 added 77.4k flip-flops (574,170 vs 496,810) of pipelining and register replicas, i.e. clock-tree load; Block RAM,
URAM and DSP scale with frequency.  Energy per image rises slightly (chip-v7 0.381, chip-v6 0.379, chip-v5 0.374 mJ/img): from
here on a faster clock buys throughput and area efficiency, not energy per image.

Earlier chips: chip-v3 22.441 W at 5.0 ns (0.377 mJ/img); chip-v4 24.846 W at 4.5 ns (0.375); chip-v5 27.822 W at 4.0 ns (0.374);
chip-v6 32.245 W at 3.5 ns (0.379); chip-v7 36.638 W at 3.1 ns (0.381).
