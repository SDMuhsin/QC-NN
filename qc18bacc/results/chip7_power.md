# chip-v7 vector-based (SAIF) power, 3.1 ns (322.6 MHz)

Routed chip-v7 (RTL 221026d, tag chip-v7; routed dcp md5 e5e62d5ca2396a39edea3586167bb29a), simulation and power step from the
committed flow at bde5388, run unmodified.
SAIF: zero-delay functional simulation of the routed netlist (VCS), one steady-state window of 8 images (26,854 cycles,
3,356.8 cycles per image; all 26 simulated images class-equal to the golden network), rescaled to 3.1 ns.
Glitch power is not included, and the figure comes from one 8-image window (no spread across windows measured).
"High" is Vivado's own confidence label for the annotation coverage, not a statement about glitch power or workload.

| | W |
|---|---|
| Total | **36.638** |
| Dynamic | 33.404 |
| Static (junction 58.7 C, Vivado default environment) | 3.234 |

Annotation: 99.1 % of design nets matched (1,046,676 / 1,055,850); Vivado confidence High.

| Component | W | | Block | W |
|---|---|---|---|---|
| Block RAM | 12.742 | | b6 | 8.136 |
| Signals | 7.687 | | b1 | 4.908 |
| CLB logic | 7.590 | | b0 | 4.852 |
| Clocks | 4.036 | | b2 | 3.365 |
| DSP | 0.834 | | b3 | 3.257 |
| URAM | 0.514 | | b5 | 2.829 |
| | | | b4 | 2.763 |
| | | | b7 | 2.520 |
| | | | stem 0.523, cls 0.144, pgd / rc / rst 0.048, top-level glue 0.059 | 0.774 |

Energy: 322.6 MHz / 3,356.8 cycles (the power window) = 96.1k img/s -> **0.381 mJ/img** (dynamic only 0.348).
At the bench's steady state (3,345.2 cycles): 96.4k img/s, 0.380 mJ/img.  P3 baseline: 14.9 W, 0.378 mJ/img.

Annotation checks (they bound the annotation gap of this SAIF, not the workload):
- X: 12,261 SAIF names X for more than half the window (411 undriven, 35 pins without a net, 11,812 absent from the routed
  netlist).  The flow classed 3 as real (a window line-buffer row-count bit in b3.c2 and two reset-tree inverter outputs); forcing
  them to SP 0.5 / 100 % toggle changes the total by +0.000 W.  A query of the routed checkpoint shows all three are dangling
  hierarchy nets with no driver and no leaf load: post-placement optimisation moved their loads to logically equivalent reset
  replicas (every engine's reset copy is released on the same cycle) and removed the emptied replicas; the netlist written for
  simulation keeps the old port names undriven.  The real nets next to them are driven and loaded (the row-count bit is reset
  through its D-input LUT from the neighbouring replica; the two inverter outputs drive 3 and 6 reset pins and sit at 0 after
  release).  A scan of about 131k leaf input pins in the affected blocks found no undriven input apart from clock pins (the
  out-of-context clock comes from a top port), unused BRAM cascade / CARRY8 inputs and two top-level input ports; check_timing
  reports no unclocked register.  chip-v6 has the same reset structure without the leftover names.
- Unannotated nets: every driven non-constant net with no SAIF name forced to SP 0.5 / 100 % toggle: +0.150 W (443,794 forced,
  434,670 rejected as DSP-internal nets that Vivado models inside the cell, 9,124 accepted).
- Name-model gap: the 53 highest-fanout nets matched by our model but not by Vivado, swept from 0 % to 100 % toggle on top of the
  forced-unannotated state, change the total by 0.215 W; an estimate (about +/- 0.11 W around the headline), not a guaranteed bound.
- Resets: one register-driven reset net above the check's 256-pin threshold (274 pins), deasserted for the whole window.  Vivado
  prints Power 33-332 once per report_power call (5 calls); attributed, as on chip-v4 to v6, to the stem's LUT-driven synchronous
  clear (u_stem lane sel[0], 30.8 % of the window, real data); the attribution was not re-proved on this netlist.

Change vs chip-v6 (32.245 W at 3.5 ns): +4.393 W = frequency scaling +3.782 (chip-v6 dynamic x 3.5/3.1) + netlist change +0.310
+ static +0.301 (hotter junction).  The netlist change is clocks +0.170 W and signals +0.132 W after scaling: timing round 5 added
26.2k flip-flops (496,810 vs 470,580).  Energy per image stays flat (chip-v6 0.379, chip-v5 0.374 mJ/img).

Earlier chips: chip-v3 22.441 W at 5.0 ns (0.377 mJ/img); chip-v4 24.846 W at 4.5 ns (0.375); chip-v5 27.822 W at 4.0 ns (0.374);
chip-v6 32.245 W at 3.5 ns (0.379).
