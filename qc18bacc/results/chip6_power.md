# chip-v6 vector-based (SAIF) power, 3.5 ns (285.7 MHz)

Routed chip-v6 (RTL 9cf4e1d, tag chip-v6; routed dcp md5 0925d5f3c837075282eb83c95aa185ce), simulation and power step from the
committed flow at 15d5d6a, run unmodified.
SAIF: zero-delay functional simulation of the routed netlist (VCS), one steady-state window of 8 images (26,854 cycles,
3,356.8 cycles per image; all 26 simulated images class-equal to the golden network), rescaled to 3.5 ns.
Glitch power is not included, and the figure comes from one 8-image window (no spread across windows measured).
"High" below is Vivado's own confidence label for the annotation coverage, not a statement about glitch power or workload.

| | W |
|---|---|
| Total | **32.245** |
| Dynamic | 29.312 |
| Static (junction 54.7 C, Vivado default environment) | 2.933 |

Annotation: 99.1 % of design nets matched (1,019,953 / 1,029,109); Vivado confidence High.

| Component | W | | Block | W |
|---|---|---|---|---|
| Block RAM | 11.285 | | b6 | 7.187 |
| CLB logic | 6.716 | | b1 | 4.302 |
| Signals | 6.692 | | b0 | 4.270 |
| Clocks | 3.424 | | b2 | 2.937 |
| DSP | 0.739 | | b3 | 2.858 |
| URAM | 0.456 | | b5 | 2.519 |
| | | | b4 | 2.389 |
| | | | b7 | 2.182 |
| | | | stem 0.464, cls 0.129, pgd / rc / rst 0.036, top-level glue 0.039 | 0.668 |

Energy: 285.7 MHz / 3,356.8 cycles (the power window) = 85.1k img/s -> **0.379 mJ/img** (dynamic only 0.344).
At the bench's steady state (3,345.2 cycles): 85.4k img/s, 0.377 mJ/img.  P3 baseline: 14.9 W, 0.378 mJ/img.

Annotation checks (they bound the annotation gap of this SAIF, not the workload):
- X: 11,521 SAIF names X for more than half the window: 0 real among those classified (35 undriven, 79 pins without a net,
  11,407 absent from the routed netlist, of which 8,735 name a cell that exists but no matching net); Vivado annotated 29 X nets
  (message limit lifted), none driven: X error 0 W.
- Unannotated nets: every driven non-constant net with no SAIF name forced to SP 0.5 / 100 % toggle: +0.132 W (444,064 forced,
  434,940 rejected as DSP-internal nets that Vivado models inside the cell, 9,124 accepted).
- Name-model gap: the 31 highest-fanout nets matched by our model but not by Vivado, swept from 0 % to 100 % toggle, change the
  total by 0.103 W; an estimate (+/- 0.10 W), not a guaranteed bound.
- Resets: the register-driven reset tree now has fanout <= 48 per register (timing round 4), below the check's 256-pin threshold,
  so the register-reset check covered 0 nets on this chip (resets unchecked by our script).  Vivado prints Power 33-332 (high-fanout
  reset asserted) once per report_power call.  On chip-v4 this warning was traced to the stem's LUT-driven synchronous clear, which is
  real data; on chip-v6 the same kind of stem clear (u_stem lane sel[0]) is asserted 30.8 % of the window, as on chip-v4 / v5.  The
  attribution of the v6 warning rests on that earlier diagnosis and was not re-proved on this netlist.

Change vs chip-v5 (27.822 W at 4.0 ns): +4.423 W = frequency scaling +3.593 (chip-v5 dynamic x 4.0/3.5) + netlist change +0.570
+ static +0.260 (hotter junction).  The netlist change is mostly clocks (+0.41 W after scaling) and signals (+0.14 W): timing
round 4 added 70.6k flip-flops (470,580 vs 399,967) of pipelining and register replicas, i.e. clock-tree load; Block RAM, logic,
DSP and URAM scale with frequency.  Energy per image stays flat (chip-v5 0.374, chip-v4 0.375 mJ/img).

Earlier chips: chip-v3 22.441 W at 5.0 ns (0.377 mJ/img); chip-v4 24.846 W at 4.5 ns (0.375); chip-v5 27.822 W at 4.0 ns (0.374).
