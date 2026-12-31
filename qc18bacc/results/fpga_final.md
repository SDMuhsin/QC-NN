# FPGA redesign: final full-chip result (2026-12-31)

Deliverable: **chip-v14** (tag chip-v14 = RTL dc03e8e), the 1-bit-activation QC ResNet-18 (CIFAR-100) rate-matched layer
pipeline on xcvu23p (Vivado 2024.2), fully routed at **2.05 ns (487.8 MHz)** — the 3-day target was 7 ns.  All routes are
out-of-context implementations of the chip top (no pin plan or board I/O timing; chip I/O constrained datapath-only, clock with
no uncertainty), one placement and route sample per point.

| | P3 (previous design) | chip-v14 | ratio |
|---|---|---|---|
| Clock | 7.0 ns | 2.05 ns | 3.4x |
| Throughput | 39,376 img/s | 145,822 img/s (3,345.2 cycles/image) | 3.7x |
| LUT | 608.6k | 331.0k | 0.54x |
| img/s per kLUT | 64.7 | **440** | 6.8x |
| Power (SAIF) | 14.9 W | 57.8 W | |
| Energy | 0.378 mJ/img | 0.398 mJ/img | 1.05x |

## Definition of done (all met)
1. Whole-network bit-exact: RTL bench 64 / 64 images exact (logits and class), +backpressure 30 / 70 exact, fault injection
   fails as it must; routed-netlist simulation class-equal on 26 / 26 images (chip14_power.md).
2. Full-chip route: WNS +0.057 ns, WHS +0.007 ns, TNS / THS 0, 934,347 / 934,347 nets routed, 0 route errors, 0 Route 35-447,
   0 DRC errors, 0 critical warnings; CLB 65.1 %, LUT 331,004, FF 599,529, RAMB36 1,441, RAMB18 76, URAM 81, DSP 595
   (chip14_route.md).  Independently checked.
3. SAIF (vector-based) power: 57.792 W (dynamic 52.297, static 5.495, junction 78.2 C), 0.398 mJ/img (chip14_power.md).
   Independently checked.

## Trajectory (each row a frozen, checked full-chip route of the whole network)

| chip | RTL | clock | LUT | img/s | img/s per kLUT | SAIF power | mJ/img |
|---|---|---|---|---|---|---|---|
| v1 | c659252 | 7.0 ns | 336.2k | 42.7k | 127.1 | | |
| v2 | a0beaac | 7.0 ns | 326.2k | 42.7k | 130.9 | | |
| v3 | cb307f4 | 5.0 ns | 314.9k | 59.8k | 189.9 | | |
| v4 | 484c8df | 4.5 ns | 315.0k | 66.4k | 210.9 | | |
| v5 | 3dbde39 | 4.0 ns | 315.4k | 74.7k | 237 | 27.822 W | 0.374 |
| v6 | 9cf4e1d | 3.5 ns | 322.7k | 85.4k | 265 | 32.245 W | 0.379 |
| v7 | 221026d | 3.1 ns | 323.4k | 96.4k | 298 | 36.638 W | 0.381 |
| v8 | a2cafc6 | 2.8 ns | 325.7k | 106.8k | 328 | 41.490 W | 0.390 |
| v9 | a2cafc6 | 2.6 ns | 326.0k | 115.0k | 353 | 44.527 W | 0.389 |
| v10 | 298d8ff | 2.4 ns | 326.6k | 124.6k | 381 | 48.618 W | 0.392 |
| v11 | 298d8ff | 2.3 ns | 328.7k | 130.0k | 395 | 50.928 W | 0.393 |
| v12 | 298d8ff | 2.2 ns | 332.4k | 135.9k | 409 | 53.039 W | 0.392 |
| v13 | e663251 | 2.15 ns | 329.9k | 139.0k | 421 | 54.575 W | 0.394 |
| **v14** | **dc03e8e** | **2.05 ns** | **331.0k** | **145.8k** | **440** | **57.792 W** | **0.398** |

img/s at the bench steady state (3,345.2 cycles per image); mJ/img over the SAIF window (3,356.8 cycles per image; on the
bench basis chip-v14 is 0.396 mJ/img, P3's 0.378 is on its bench throughput).  The steady-state cycle count is 3,345.2 for
every row (first-image latency grew by a few cycles from the added pipeline stages: 19,963 at v10, 19,969 at v14).  After v2
the gains are clock rate: the timing rounds pipelined, replicated high-fanout registers and registered hard-block inputs /
outputs, spending flip-flops (FF 398k at v3 -> 600k at v14, +50 %) and 32 DSP (563 -> 595, classifier products) while LUT rose
5 % (314.9k -> 331.0k).  Energy per image stays at 0.37-0.40 mJ while throughput per LUT rises 3.5x from v1.

## Where it stops
- At 2.05 ns the worst paths are the classifier operand broadcast (fanout 112, wire only), then code-memory BRAM reads and
  wire-only hops into BRAM / LUTRAM enables; hold margin is +0.007 ns.  Round 11 meant to keep the classifier DSP P registers
  by adding a fabric register after them, but synthesis absorbed that register into the DSP and the placer still moves the P
  register of 28 classifier DSPs (and the output register of 8 BRAMs) into fabric.
- At 2.10 / 2.00 ns, round 11 hit a Vivado router behaviour: when the first route pass misses timing, the router re-places
  cells and keeps the old routes of already-routed nets, leaving nets with routing errors (69 at 2.10 ns, 75 at 2.00 ns) while
  reporting success; our status marks such runs FAIL.  A separate reroute entry (branch flow-rr: incremental route_design with
  the run's strategy, phys_opt when WNS < 0) re-routed the 2.10 ns checkpoint to a PASS (WNS +0.003, 431 img/s per kLUT, below
  chip-v14).  Reopened in Vivado, both source checkpoints report no routing errors (2.10 ns: WNS 0.000; 2.00 ns: WNS -0.003),
  so the errors may exist only in the routing session and not in the saved checkpoint; unresolved.  2.00 ns rerouted: FAIL
  (each AggressiveExplore pass missed timing, re-placed cells and left new conflicts: 691 nets with routing errors after the
  3-pass limit).
- Power limits (all in chip14_power.md): zero-delay simulation (no glitch power); reset / sync set-reset activity not verified;
  k-match (+0.630 W from the headline at 100 % toggle) and forced-unannotated (+0.256 W over the headline) numbers are
  sensitivities, not bounds; 21 live nets Vivado treats as X are known in the simulation (forcing them: +0.007 W).

## Reproduce
Tags chip-v1 .. chip-v14 (each tag is the routed RTL commit, except chip-v1, which is on the route write-up commit b5b653b with
the same hardware tree as the routed RTL c659252); per-chip route and power write-ups in this folder (chipN_route.md /
chipN_power.md: file numbers follow the run index, the chip version is in each title).  Flow: qc18bacc/hw/rd/impl (launch.sh -c <commit> -p <period>,
strategy explore; saif_launch.sh for power).
