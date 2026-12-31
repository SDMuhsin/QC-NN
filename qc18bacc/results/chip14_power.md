# chip-v14 vector-based (SAIF) power, 2.05 ns (487.8 MHz)

chip-v14 = RTL dc03e8e (timing round 11) routed at 2.05 ns (routed dcp md5 d0183dbb6f7803de9f07ba47fddeeb21; see chip14_route.md).
Simulation and power step from the committed flow, method and wording as in chip10_power.md.  The run was launched with
`-c dc03e8e` (so the run records dc03e8e and its server source is the dc03e8e archive) instead of the flow commit 822269c used for
chip-v10..v13; the implementation flow (impl/) and the testbench sources (tb/*.sv) are identical in the two commits, and the SAIF
step compiles only tb_chip.sv, the routed-netlist simulation model, glbl and the unisim library.  Zero-delay functional
simulation of the routed netlist, one steady-state window of 8 images (26,854 cycles, 3,356.8 cycles per image); glitch power not
included; "High" is Vivado's label for annotation coverage.

Functional result of the routed netlist: class-equal to the golden network on all 26 simulated images (17 of 17 in the window), no
error, chip testbench PASS; first-image latency 19,969 cycles.

| | W |
|---|---|
| Total | **57.792** |
| Dynamic / static | 52.297 / 5.495 (junction 78.2 C, Vivado default environment) |

Design nets matched 99.2 % (1,144,378 / 1,153,687); confidence High.

| Component | W | | Block | W |
|---|---|---|---|---|
| Block RAM | 19.268 | | b6 | 12.612 |
| Signals | 12.313 | | b0 | 7.683 |
| CLB logic | 11.320 | | b1 | 7.581 |
| Clocks | 7.301 | | b2 | 5.275 |
| DSP | 1.318 | | b3 | 5.131 |
| URAM | 0.777 | | b5 | 4.468 |
| | | | b4 | 4.256 |
| | | | b7 | 3.882 |
| | | | stem, cls, pgd, rc, rst, top glue | 1.409 |

The last row is stem 0.884, cls 0.257, pgd 0.080, rc 0.032, rst 0.014 and 0.142 W not assigned to any block (dynamic total minus
the sum of the blocks); chip-v13: 1.339.

Energy: 487.8 MHz / 3,356.8 cycles (window) = 145.3k img/s -> **0.398 mJ/img** (dynamic only 0.360); at the bench steady state
(3,345.2 cycles) 145.8k img/s, 0.396 mJ/img.

Annotation checks:
- X: 7,105 SAIF names X for more than half the window.  6,084 match no net of the routed design and add no power by themselves;
  they were not traced one by one.  510 are undriven nets without loads and 506 are pins without a net.  5 names resolve to live
  reset-tree nets (a LUT1 inverter driving 6-10 FDRE reset pins, fed by a reset-synchronizer flop); the committed read-only query
  (xq_pinnet.tcl, diag-x7 0c5b157) traced each as a hierarchy port that optimisation replaced by a new port (old port never
  assigned in the simulation netlist, no driver and no load in the routed design; live net annotated).
- Vivado additionally applied X (Power 33-288) to 21 live nets: the valid flop output of PEs 1-5 in the b0 / b1 binary chains
  (o_vld_reg_0, 20 nets) and one b6 output-stage flag (hv_reg_0).  Traced: each is the Q net of a flop (FDRE) with real loads
  (11 to 49), and the SAIF record of each of these nets at its own scope is fully known (no X), as are the records of their D
  nets.  X records with related names (o_vld_reg / o_vld_reg_0 on PE 0, o_vld_reg_1 / _2 on PEs 1-5, hv_reg_1 / _2) exist; in
  the routed design they are hierarchy pins without a net (44) or undriven nets without loads (2), and in the simulation netlist
  the PE 0 ones are unused ports; they appear with the round-11 accumulator interface change.  Why Vivado applies X to the 21 live
  nets is not established.  No live net in the simulation is X, so the class-equal result stands; forcing all 26 X-applied nets
  is bounded at +0.007 W.
- Nets Vivado leaves unannotated: 9,309 = 8,056 GND / VCC + 68 k-match + 1,185 nets Vivado counts as design nets and our model as
  pins inside primitive macros.  Forcing every driven non-constant flat net without a SAIF name to SP 0.5 / 100 % toggle adds
  +0.249 W on top of the X-forced state (+0.256 W over the headline).  Vivado accepts 9,251 of the 469,213 forced nets and models
  the rest inside hard blocks; this is a sensitivity over the accepted nets, not a bound on the 1,185 macro-pin nets.
- k-match: the 68 nets swept 0 % -> 100 % toggle change the total by 0.503 W (a sensitivity).  The sweep points do not sit on the
  headline state (0 %: 57.919 W); measured from the headline 57.792 W the 100 % point is +0.630 W.
- Resets (not verified): the register-driven reset check found 0 candidate nets, so it tests nothing for this netlist.  Vivado
  reports Power 33-332 after 4 of 5 report_power calls.  The synchronous set/reset check names one stem net (279 pins) at static
  probability 0.5; the SAIF has a record for it (static probability 0.31), but Vivado did not apply it.  Reset and sync set/reset
  activity is an open limitation of this estimate.

Change vs chip-v13 (54.575 W at 2.15 ns): +3.217 W, made of three parts:
- frequency x 2.15/2.05: +2.416.  Block RAM and URAM scale exactly.
- netlist: +0.350.  Signals +0.177, clocks +0.150, CLB +0.023 (5,122 more flip-flops), DSP +0.001.
- static: +0.451 (hotter junction, 75.2 -> 78.2 C).

Energy per image: chip-v9 0.389, chip-v10 0.392, chip-v11 0.393, chip-v12 0.392, chip-v13 0.394, chip-v14 0.398 mJ/img.
