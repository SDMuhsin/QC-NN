# fp16acc on FPGA: sign-off at 10 ns (100 MHz), clock sweep to 3.5 ns (285.7 MHz), and the evidence

Commit **9bd722c**. Part xcvu23p-vsva1365-2-e (speed -2, E grade), Vivado 2024.2, VCS S-2021.09-SP1-1.
Flow `qc18bacc/fpga/run.sh` with the design file `fp16acc/fpga/qf_chip.design` (steps vectors, vecs, synth, impl, sim,
power, verdict, check); done = `QB_FPGA_VERDICT PASS part xcvu23p-vsva1365-2-e period 10 io 0.5`.
Run of record: host engr-tau-05, 2026-12-09, clock period 10 ns (job start 14:07 UTC, done 22:14 UTC).
Design: binary16 (FP16) activations on a parallel datapath with exact fixed-point sums and one round-to-nearest-even per
stored activation; ternary weights as in the 1-bit design; one column of 16 processing
elements with 9 kernel terms each; map memories in block RAM;
per-channel scale multiplier in DSP48E2; int8 fully connected head (CIFAR-100, 100 logits).
The same commit, with only the period argument changed, also passes the complete gate set (route, routed-netlist
simulation, SAIF power, verdict, check) at 7, 5, 4 and 3.5 ns; see the sweep section. The claims below are written for
the 10 ns run of record.

## Claims (wording to use) and evidence

| # | Claim | Evidence |
|---|---|---|
| 1 | Timing closed **out of context** at 10.000 ns (100 MHz): routed WNS +1.541 ns, WHS +0.008 ns, pulse-width slack (WPWS) +4.458 ns, 0 failing endpoints; 0 unrouted nets (the one OOC clock net `clk` excluded by design), 0 routing errors, 0 DRC errors, 0 latches, 0 black boxes. check_timing: 0 no-clock, 0 constant-clock, 0 pulse-width-clock, 0 unconstrained internal endpoints, 0 missing input / output delays, 0 multiple-clock, 0 generated-clock, 0 loops, 0 latch loops (150 inputs have a max-only port delay by design). Worst setup path: 8.294 ns, 0.078 ns logic and 8.216 ns route, 0 LUT levels (register to register). | Digest `impl_gates`, `timing_summary`, `check_timing`, `setup_path_*`; archive `chip/rpt/route_check_timing.rpt`, `chip/rpt/route_timing.rpt`. |
| 2 | Functional simulation of the **routed netlist** reproduces all 100 logits of the golden network exactly on each of the 3 sign-off images (validation images 60, 0, 61): 300 logits, 0 errors, 0 timeouts; `QF_CHIP_TB GLS images 3 done 3 err 0 timeout 0 logits 300 cycles 755088 abort 20000 habort 173204 hammer distinct 3 PASS`. | Digest `gls_pass`, `qf_chip_img0..2` (each: `logits 100/100 writes 0 err 0 PASS`); the run's simulation log. |
| 3 | The golden network (integer-exact model of the chip) scores **67.99 %** top-1 on the CIFAR-100 test set (10,000 images); the float network scores 67.93 %; the argmax differs on 35 images (0.35 %); 0 saturations. The test set was evaluated exactly once, on tree 4630111; no python file changed between 4630111 and 9bd722c (`git diff --stat 4630111 9bd722c -- '*.py'` is empty). Checkpoint sha256 `3e6ee422a401c756b25c62872b6eb8de84265507f33ce88e0804a58973a8633d`. | `runs/fp16acc/testset_4630111.log` (last line); `vec_ckpt` line of `fp16acc/fpga/qf_chip.design`; digest `vectors` (same sha256). |
| 4 | Throughput at 10 ns: **570.4 images/s** (175,303 cycles from `go` to the last logit, 1.753 ms per image; the same count on all 3 images); **245.95 M executed ops per image** (2 x 122,976,640 nonzero ternary MACs on real input channels, equal to the network's own op count); **0.1403 TOPS**. Counted as in the 1-bit record: 2 x executed ternary MACs, no dense-equivalent counting. The larger count that includes the stem's zero-padded input lanes is 123,504,000 MACs (247.01 M ops); the count without padding is 106,815,936 MACs (213.63 M ops). | Digest `qf_chip_img0..2` (`last_logit +175303`); compiler statistics of the exported program, `prog/stats.txt`, last 4 lines (`ternary MACs`, `non-padding`, `real-channel`, `qc18b.opcount terms`). Formulas: images/s = 1 / (175,303 x 10 ns); TOPS = 245,953,280 x images/s. |
| 5 | Power **7.438 W** (5.571 dynamic + 1.868 device static), Vivado report_power of the routed out-of-context design annotated with a SAIF from the routed-netlist simulation, confidence **High**, 778,533 / 784,155 nets matched (99.28 %); typical process, 25.0 C ambient, junction 31.8 C (effective TJA 0.9 C/W), max ambient 93.2 C. Window: one image, 176,330 cycles (validation image 0). TOPS/W 0.0189. A vectorless estimate of the same design (no activity file) gives 3.590 W, confidence Medium; it is not the sign-off number. | Digest `power_total`, `power_line`, `power_temp`, `power_confidence`, `qf_chip_vsaif`; archive `power/rpt/power_saif.rpt`. TOPS/W = 0.1403 / 7.438. |
| 6 | Utilisation after route (xcvu23p, 1,029,600 CLB LUTs): CLB LUTs 279,737 (27.17 %; logic 271,465, memory 8,272, of which SRL 8,240); CLB registers 274,704 (13.34 %); CARRY8 8,161 (6.34 %); CLB slices 49,123 / 128,700 (**38.17 %**); block RAM 669.5 tiles (31.70 %; RAMB36 667, RAMB18 5); DSP48E2 32 (2.42 %); URAM 0 / 352. Split (LUT / FF / RAMB36 / DSP): core 216,914 / 222,550 / 0 / 16; maps 53,295 / 29,438 / 576 / 0; head 1,630 / 1,516 / 15 (+1 RAMB18) / 16; weights 156 / 290 / 64 / 0; sequencer 230 / 278 / 0 / 0. | Digest `util_*`, `hier1..6` (post-route hierarchical utilisation). |

## Comparison with the 1-bit sign-off (qc18bacc, 41da222, 7 ns)

| Item | 1-bit (`qc18bacc/results/fpga_7ns.md`) | fp16acc at 10 ns | fp16acc at 3.5 ns | Label (fp16acc) |
|---|---|---|---|---|
| Activations | 1-bit (stem int8 image, block 6 int8) | binary16 (FP16) | same | design fact |
| Datapath | 1-bit activations, ternary weights | parallel FP16 with exact fixed-point sums, 1 rounding per stored activation, ternary weights | same | design fact |
| Array | 73,728 MAC slots | 1 column x 16 processing elements x 9 kernel terms; 312,606,720 MAC slots clocked per image in 168,256 active cycles = 1,857.9 slots per active cycle; fill 0.3951 | same | design fact; slots per cycle derived (312,606,720 / 168,256) |
| Clock period | 7 ns (142.9 MHz) | 10 ns (100 MHz) | 3.5 ns (285.7 MHz) | measured (timing met at this period) |
| WNS / WHS (routed) | +0.010 / +0.009 ns | +1.541 / +0.008 ns | +0.063 / +0.010 ns | measured |
| LUT | not stated | 279,737 (27.17 %) | 279,761 (27.17 %) | measured |
| FF | not stated | 274,704 (13.34 %) | 274,932 (13.35 %) | measured |
| CLB fill | 86.93 % | 38.17 % | 38.63 % | measured |
| Block RAM | not stated | 669.5 tiles (31.70 %) | 669.5 tiles (31.70 %) | measured |
| DSP | not stated | 32 (2.42 %) | 32 (2.42 %) | measured |
| Test top-1 of the golden | 63.38 % | 67.99 % | 67.99 % (same golden model) | measured (once, tree 4630111) |
| Cycles per image | 3,842 mean (steady state) | 175,303 | 175,303 | measured |
| Images per second | 37.2 k | 570.4 | 1,629.8 | derived |
| Executed ops per image | 239.7 M | 245.95 M | 245.95 M | derived |
| TOPS | 8.91 | 0.1403 | 0.4009 | derived |
| Power | 14.315 W (High) | 7.438 W (High) | 18.292 W (High) | measured |
| TOPS/W | 0.62 | 0.0189 | 0.0219 | derived |
| Images in routed-netlist simulation | 125 | 3 | 3 | measured |

Legend: measured = read from a tool report or a simulation log of this design (Vivado timing / utilisation / power
reports, VCS simulation of the routed netlist, the golden model's test run); derived = arithmetic on measured numbers
(formulas in claims 4 and 5); estimated = anything else. No number in this file comes from a physical board.

The fp16acc golden model scores 4.61 points higher in test top-1 than the 1-bit golden model (67.99 % against 63.38 %;
two different trained networks). The cost is throughput. An image takes 175,303 cycles instead of 3,842 (45.6 times
more) and the clock is 1.43 times slower (10 ns against 7 ns); together that is 65.2 times fewer images per second
(37.2 k / 570.4). At 3.5 ns the same design gives 1,629.8 images per second, 22.8 times fewer than the 1-bit record,
at 18.292 W. The cycle count follows from the array size: the single column clocks 1,857.9 MAC slots per active
cycle on average, against 73,728 MAC slots in the 1-bit array (a ratio of 39.7). The device is mostly empty (38.17 % CLB
fill, 2.42 % DSP), so the throughput limit is the size of the array (one column of 16 elements), not the fabric.

## Clock sweep on the same commit (same flow, only the period argument changed)

Routed WNS / WHS are read from the job logs of each run. The clock of a row is 1 / period: the period at which the
route met timing (out of context).

| Period | Clock (1 / period) | Routed WNS | WHS | Simulation (bit-exact logits / errors) | Power (W, confidence) | Verdict | Images/s | TOPS | TOPS/W | Run dir (host) |
|---|---|---|---|---|---|---|---|---|---|---|
| 10 ns | 100 MHz | +1.541 ns | +0.008 ns | 300 / 300 logits, 0 errors | 7.438, High | PASS | 570.4 | 0.1403 | 0.0189 | engr-tau-05 `/tmp/ckp908/fp16acc/9bd722c` |
| 7 ns | 142.9 MHz | +0.819 ns | +0.010 ns | 300 / 300 logits, 0 errors | 9.903, High | PASS | 814.9 | 0.2004 | 0.0202 | engr-tau-07 `/tmp/ckp908/fp16acc/9bd722c_p7` |
| 5 ns | 200 MHz | +0.418 ns | +0.010 ns | 300 / 300 logits, 0 errors | 13.176, High | PASS | 1,140.9 | 0.2806 | 0.0213 | engr-tau-07 `/tmp/ckp908/fp16acc/9bd722c_p5` |
| 4 ns | 250 MHz | +0.287 ns | +0.010 ns | 300 / 300 logits, 0 errors | 16.146, High | PASS | 1,426.1 | 0.3508 | 0.0217 | engr-tau-07 `/tmp/ckp908/fp16acc/9bd722c_p4` |
| 3.5 ns | 285.7 MHz | +0.063 ns | +0.010 ns | 300 / 300 logits, 0 errors | 18.292, High | PASS | 1,629.8 | 0.4009 | 0.0219 | engr-tau-05 `/tmp/ckp908/fp16acc/9bd722c_p3p5` |

Each of the 7, 5, 4 and 3.5 ns routes has 0 unrouted nets, 0 routing errors and 0 DRC errors.
Every row has its complete gate set on commit 9bd722c: the impl gate line, the simulation PASS line (the same line at
every period), SAIF power at High confidence, `QB_FPGA_VERDICT PASS ... period <P>` and check rc 0, with the same sealed
vectors. The golden accuracy and the bug hunts belong to the commit and do not depend on the period. The 7, 5, 4 and
3.5 ns runs were each run once; only the 10 ns run was repeated on a second host.

Detail per period:

| Period | Pulse-width slack | Dynamic (W) | Static (W) | Junction (C) | Nets matched | CLB slices | Worst setup path |
|---|---|---|---|---|---|---|---|
| 10 ns | 4.458 | 5.571 | 1.868 | 31.8 | 778,533 / 784,155 (99.28 %) | 49,123 (38.17 %) | 8.294 ns, 0 LUT levels, 99.06 % route, map command register to a map select register |
| 7 ns | 2.958 | 7.969 | 1.934 | 34.1 | 778,833 / 779,172 (99.96 %) | 49,769 (38.67 %) | 6.018 ns, 0 LUT levels, 98.7 % route, column code register to a processing-element copy register |
| 5 ns | 1.958 | 11.145 | 2.031 | 37.1 | 778,821 / 779,040 (99.97 %) | 49,179 (38.21 %) | 3.976 ns, 0 LUT levels, 98.0 % route, map write-data register to a map block RAM data pin |
| 4 ns | 1.458 | 14.016 | 2.131 | 39.9 | 778,789 / 779,150 (99.95 %) | 49,286 (38.30 %) | 3.531 ns, 0 LUT levels, 97.8 % route, map read-enable register to its copy |
| 3.5 ns | 1.208 | 16.082 | 2.210 | 41.8 | 778,761 / 779,225 (99.94 %) | 49,721 (38.63 %) | 3.096 ns, 7 LUT levels, 2.390 ns logic (77.2 %) and 0.706 ns route, head weight block RAM to a head register |

What limits the clock (worst 200 setup paths of the 5 ns route, binned by source and destination family; slack
0.418 to 0.7 ns):
- 132 paths end at a RAMB36E2 pin: 110 from the map-memory write data / address registers (fanout about 78, 3.78 ns
  route, 0.08 ns logic, 0 LUT levels), 21 from the head's replicated data register (fanout 23, 3.89 ns route).
- 66 paths register to register inside the map block (34 + 8, fanout up to 203) and inside the column (24, fanout 16).
- All but one path have 0 to 1 LUT levels; logic is about 0.08 ns and route 3.7 to 4.2 ns per path. The single path
  from a block RAM output (7 LUT levels, 2.45 ns logic, in the weight decode) has 0.694 ns slack.
- Hard blocks: the cells checked have the block RAM output register on (DOA_REG = 1, DOB_REG = 1) and the DSP48E2 input,
  multiplier and output registers on (AREG = 2, BREG = 2, MREG = 1, PREG = 1). The block RAM minimum period is 1.569 ns
  against the 5.000 ns clock (slack 3.431 ns), so the block RAMs themselves are not the limit.
At 3.5 ns the worst path is no longer a register hop: it runs from the head's weight block RAM through 7 LUT levels
(2.390 ns logic, 0.706 ns route) into a head register.
Reading: the slowest paths are register hops with 0 LUT levels from one register to many block RAM pins or to all 16
processing elements. The limit is register fanout across fixed block RAM sites and the element array, not logic depth
and not a hard block. The levers are replicated registers per column or per element group, one more pipeline stage
where a register feeds all elements, and one more register in the weight decode (the 7-LUT-level path). For throughput,
a second column in the unused fabric. Below 3.5 ns the first lever is one more pipeline register behind that block RAM
read in the head.

## Caveats that must be stated

- **Out of context.** Clock source declared as a global buffer with an estimated clock tree; the clock uncertainty of
  the worst path is 0.035 ns (Vivado's default system jitter, total system jitter 0.071 ns, discrete jitter 0,
  phase error 0), no MMCM / PLL jitter or phase error. Not an in-system clock rate.
- **Margin.** 10 ns is the feasible-first point (WNS +1.541 ns). The 3.5 ns margin (+0.063 ns) is thin for an
  out-of-context run with the default 0.035 ns clock uncertainty; 4 ns (+0.287 ns) is the more robust figure. The 1-bit
  record's own margin at 7 ns is +0.010 ns.
- **Ports and host.** Inputs and outputs carry a 5 ns (0.5 x period) max-delay budget on the in-block path only; no
  I/O interface timing. No host interface (AXI / PCIe / DMA) is implemented: the bench writes the program, the image
  and the `go` through the host port (one write per cycle, only while `st_idle` = 1); the host loads the program and
  the image, and applies the argmax to the 100 logits it reads back (the chip outputs logits, not a class).
- **Power.** Whole-device static; I/O, clock generation, a routed clock tree and glitch power (zero-delay SAIF) are
  excluded. One image window of 176,330 cycles (validation image 0). At 10 ns, 5,622 of 784,155 nets (0.72 %) have no
  simulation activity match and use Vivado defaults (0.03 to 0.06 % at the other periods; detail table). Vivado's
  "net in unknown state" warnings of the SAIF read concern only
  unconnected pins of hard blocks and unused vector bits of the netlist; no design net with a load is affected (finding
  of a separate check of the SAIF against the netlist).
- **Accuracy** is the golden model's (67.99 %), measured once on the test set, on tree 4630111; the python sources are
  unchanged since (empty `git diff --stat`). The golden model, not the netlist, was run on the 10,000 images.
- **Coverage.** The routed-netlist simulation covers 3 images (the 1-bit record has 125). Saturation and extreme-shift
  cases are exercised only at block level (the golden model saw 0 saturations on the test set). The head is int8.
  The bench's default sequence also exercises the host contract around the three
  images: resets from
  idle, in the convolution phase (`abort`) and in the head phase (`habort`), aborted runs, junk host input while busy.
- **Sealed vectors.** The test vectors are sealed by checksums that guard against accidents (stale or mixed files), not
  against deliberate forgery. A re-export is not byte-identical (a runtime line in the statistics file).
- **Tool versions** are recorded by the job script, not by the verdict line.
- **Review.** Independent bug hunts of the RTL, of the golden model and compiler, and of the flow and benches found no
  blocking defect on this commit (the RTL and golden-model hunts ran on 0084e48, whose files in those scopes are
  byte-identical to 9bd722c). The hunts class as blocking only a defect that lets a gate pass on bad evidence, or a
  wrong netlist or result, when the documented sequence is followed; defects that fail safe, or that need a deviation
  from the documented sequence, are classed latent and remain open: flow and benches 4 latent + 1 cosmetic, RTL 2
  latent + 2 cosmetic, golden model and compiler 2 latent + 1 cosmetic. An earlier
  hunt on 0084e48 found that the verdict did not bind the vector files to the
  result; 9bd722c fixes this (sealed vectors).
- **Reproductions.** Four digests cover the run of record (9bd722c, engr-tau-05), the same commit from scratch on a
  second host (9bd722c, engr-tau-07, finished 2026-12-10 00:30 UTC) and the previous commit 0084e48 (same RTL, older
  flow) on two hosts (engr-tau-07, engr-tau-04). Identical in all four: the impl gate line (WNS +1.541, WHS +0.008,
  WPWS +4.458, 0 unrouted / routing / DRC errors), the timing summary, the utilisation (279,737 LUT, 49,123 CLB
  slices), the power line (7.438 W, High, 778,533 / 784,155 matched), the simulation PASS line, the verdict line (apart
  from the run path) and the md5 of the routed netlist without comment lines (9037665939dec574ab154c0d65aa3f0f).
  Different: host, job times, and the checksums of the checkpoint (route.dcp, synth.dcp) and SAIF files.
- **No hardware measurement.** No number in this file comes from a physical board.

## Reproduce

```
git archive 9bd722c fp16acc qc18bacc nn qc qc18 qc18b | tar x -C <tree>   # also place runs/fp16acc/s8kd_s0/best.pt
R=qc18bacc/fpga/run.sh; export QB_FPGA_DESIGN=fp16acc/fpga/qf_chip.design
$R vectors V runs/fp16acc/s8kd_s0/best.pt --images 60 0 61      # V new: PROG=V/prog, I0 I1 I2 = V/img60 V/img0 V/img61
$R vecs V/prog V/img60 V/img0 V/img61
$R synth S xcvu23p-vsva1365-2-e 10; $R impl S 10
QB_FPGA_SAIF=S/g.saif $R sim S V/prog V/img60 V/img0 V/img61
$R power P S/route.dcp 10 S/g.saif; $R verdict S S S P; $R check S
```

Other periods: replace 10 by 7, 5, 4 or 3.5 in the synth, impl and power steps.

Step syntax and the run-directory rules are in `fp16acc/fpga/README.md` and `qc18bacc/fpga/README.md`.

## Evidence locations (lab compute hosts, home dir of the run account)

- `~/fp16acc_xfer/evidence/attempt4_9bd722c_tau05/` (71 files; `MANIFEST.md5`, md5 dac7a01ce90ef4025ed404c27bcf2f48):
  the sign-off run of 9bd722c. Digest of 65 `key: value` lines: `~/fp16acc_xfer/evidence_digest_9bd722c_tau05.txt`.
- `~/fp16acc_xfer/evidence/attempt5_9bd722c_p7_tau07/` (71 files; `MANIFEST.md5`, md5 29f02a496cd477cf9966c07f0d7ec2aa):
  7 ns, engr-tau-07. Digest: `~/fp16acc_xfer/evidence_digest_9bd722c_p7_tau07.txt`.
- `~/fp16acc_xfer/evidence/attempt6_9bd722c_p5_tau07/` (71 files; `MANIFEST.md5`, md5 6ccb7c70889fced302a94d10089c6715):
  5 ns, engr-tau-07. Digest: `~/fp16acc_xfer/evidence_digest_9bd722c_p5_tau07.txt`.
- `~/fp16acc_xfer/evidence/attempt7_9bd722c_p4_tau07/` (71 files; `MANIFEST.md5`, md5 a6b83794652e249a7464f5edccc1fc49):
  4 ns, engr-tau-07. Digest: `~/fp16acc_xfer/evidence_digest_9bd722c_p4_tau07.txt`.
- `~/fp16acc_xfer/evidence/attempt8_9bd722c_p3p5_tau05/` (71 files; `MANIFEST.md5`,
  md5 3768eed261b190a8c5800c12819db41d): 3.5 ns, engr-tau-05.
  Digest: `~/fp16acc_xfer/evidence_digest_9bd722c_p3p5_tau05.txt`.
- `~/fp16acc_xfer/evidence/attempt3_0084e48_tau04/` (`MANIFEST.md5`, md5 5878624f225f91518d6a242e32c65eaa): the run of
  0084e48 (same RTL, older flow). Digest: `~/fp16acc_xfer/evidence_digest_0084e48_tau04.txt`.
- `~/fp16acc_xfer/evidence_digest_9bd722c_tau07.txt`: the same commit from scratch on engr-tau-07.
- `~/fp16acc_xfer/evidence_digest_0084e48_tau07.txt`: the previous commit on engr-tau-07 (with the tau04 digest above).
- Golden test-set log: `runs/fp16acc/testset_4630111.log` in the repository's run area.
