# rd1: level-0a route gate, bit-exact binary leaf PE (lpe), 7.000 ns, xcvu23p-vsva1365-2-e

Code: `git archive 03292ec qc18bacc/hw/rd` (VERSION file = 03292ec) in each run dir. Flow = rd0 m26/m48 flow (`rd0_arch.md` §5): OOC synth `-keep_equivalent_registers`, `opt_design -hier_fanout_limit 512`, place, `phys_opt AggressiveFanoutOpt`, route, `phys_opt`. Run dirs on tau17: `/tmp/ckp908/qc18bacc/rd1/s1c` (single), `/tmp/ckp908/qc18bacc/rd1/c200c` (in context). All paths below are under these dirs: `viv.log`, `rpt/*.rpt`.
Harness (new scaffolding, not repo code), md5: `rd1_harness.sv` 99188d58a486cbd230aa45f7c4975bca, `flow.tcl` 4e9366fe3393becb3daa62a4a0681ac0, `clk.xdc` e12a94088cf7c73d05d8299c84771ce0, `run.sh` e2b17e587069d960f77cbe237f746450; analysis tcl (prefix md5) `leaf.tcl` a62b4af8, `cells.tcl` d2c93d95, `cells2.tcl` 50efab82, `cells3.tcl` 357017ca. Source copy: `/tmp/claude-0/s/234660785637/scratchpad/rd1/`.
Harness: `rd1_grp` = 5 PEs in `lpe_chain` (carry_in(p) = part_sum(p+1), PE 4 MERGE 0) + a group-local 288-b window register bank `w` (shift + feedback of the group's own XOR-collected outputs); a_in, ld_code (distinct data), ld/pl/cfg stimulus are rotated views of `w` (nothing constant); outputs XOR-collected, registered, then a registered global XOR tree to 1 bit. 40 groups = 200 PEs. Single run: `G=1 NPE=1 CHAIN=0` (one lpe, MERGE 1, part_sum observed).

## Verdict: gate FAILS on LUT/PE only
| gate item | limit | measured | |
|---|---|---|---|
| LUT/PE | <= 2,100 | single 2,408; in context mean 2,296 (hier row, includes ~96-163 harness LUT [E]) | **FAIL** |
| 35-447 | none | 0 (`c200c/viv.log`: only two 35-443 info lines) | pass |
| leaf reg-reg WNS | >= +1.0 | +3.670 (`rpt/leaf200.rpt`) | pass |
| 0 unrouted | 0 | 0 errors, 722,333 / 722,333 nets routed (`rpt/route_status.rpt`) | pass |
Even with the harness LUTs removed (estimate 2,150-2,250 [E]) the PE is above 2,100 by ~50-150. Do not change the RTL (task rule); the PI decides.

## 1. Single lpe (`s1c/rpt/route_util.rpt`, `route_util_hier.rpt`)
- PE (hier row `g_s.g_pe[0].u_pe`): **2,408 LUT** (2,203 logic + 124 LUTRAM + 81 SRL), **1,603 FF**, **5 B36**, **40 CARRY8** (8 sel, 24 acc, 8 pmem), 0 DSP. WNS +3.419, WHS +0.010 (hold floor), 0 routing errors (`viv.log` RD_WNS).
- BRAM output registers: all 5 RAMB36E2 of `u_cmem` have `DOA_REG=1 DOB_REG=1` (`rpt/bram_props.rpt`, via get_property on the routed netlist). Both registers absorbed. (Two earlier harness versions had a data bug (identical code bits, Vivado decloned a B36, and one B36 had no output register); superseded, see end.)
- Hier split, physical LUT (`route_util_hier.rpt`): u_sel 1,216, u_cmem 628, u_acc 347, u_pmem 157 (124 LUTRAM), u_seq 43, lpe top 20 = 2,411. **Attribution caveat:** Vivado places the xr stage LUT5s (576, INIT B0408070, driving `u_sel/xr_reg`) in the `u_cmem` row, and 72 harness LUT2 (BRAM data XOR) + `ld_we`/`pl_we` ANDs too (`rpt/cmem_cells.rpt`, `cmem_lut5.rpt`); `u_acc` holds ~84 harness LUT of the output XOR. Hier rows are therefore not clean per-submodule numbers.
- Logical LUT cells binned by the register family each feeds (`rpt/lut_families.rpt`; logical cells, LUT6_2 pairs make the sum exceed the physical 2,203): select xr 1,152 (2.0 per slot, 576 slots); popcount ps 800; lane add pt 192; acc 104; merge adder (tot) 104; compare o_bit 112; seq 53; harness ~163 (BRAM-data XOR + we + red XOR). Plus 124 LUTRAM + 81 SRL (pmem word table, control/parameter delay lines).

## 2. In context: 40 groups x 5 PEs = 200 PEs, 1,000 B36 (`c200c`)
- Chip (`route_util.rpt`): CLB LUT 464,165 (45.08 %, 2,321 per PE incl. all harness), LUT as logic 423,005, LUTRAM 24,800, SRL 16,360, FF 334,306 (16.2 %), CARRY8 7,360, B36 1,000 / 2,112, **CLB fill 62.53 %** (80,470 / 128,700; gate >= 46 %).
- No trimming: all 200 `u_pe` rows present, 5 B36 each, 1,000 `DOA_REG=DOB_REG=1` (`bram_props.rpt`). Per position, 40 groups each (`route_util_hier.rpt`): p0 2,296-2,299 LUT / 1,513 FF; p1 2,405-2,407 / 1,601; p2 2,296-2,299 / 1,601; p3 2,297-2,299 / 1,601; p4 (MERGE 0) 2,241-2,245 / 1,600. Spread across groups <= 3 LUT (packing only). p0 has no part_sum hold registers (unobserved, trimmed as in the real chain); p4 has no carry adder. p1 is ~108 LUT above p0/p2/p3, unexplained, not investigated. Mean 2,296 per PE (u_chain 11,476-11,479 / 5).
- Timing, all paths (`route_timing.rpt`): **WNS +0.822, WHS +0.010, TNS 0.000** (0 failing of 692,227 endpoints), 0 hold violations. **Leaf reg-reg (both ends inside `u_pe`, 367,000 sequential cells, `rpt/leaf200.rpt`): worst +3.670 ns, 200th +4.238 ns.**
- Congestion lines as printed (`viv.log`): placer "Post-Placement Estimated Congestion": Global 1x1, Long 1x1, Short N 2x2 / S 2x2 / E 4x4 / W 4x4. Router "Number of Nodes with overlaps": 133,567 -> 6,994 -> 56 -> 3 -> 0 (then 60 -> 4 -> 0 in the post-route phys_opt phase); Global V / H routing utilisation 10.55 / 12.72 %; 35-443 info x2 (iter 2, iter 22); **35-447: 0**.

## 3. Worst-200 bins (`rpt/route_paths200.rpt`, `leaf200.rpt`, `stim2leaf.rpt`; `rd0/bin.py`)
| set | slack | route / logic | LUT levels | data fanout median / max | hard block on path | families |
|---|---|---|---|---|---|---|
| all paths, worst 200 | +0.822 .. +3.285 | 3.54 / 0.16 ns (96 % route) | 0.7 | 124 / 159 | 35 of 200 (LUTRAM WE) | 100 % harness: `d2_reg/r2_reg -> sd_reg/rs_reg[]` 35 (one reg fans to 40 groups across the chip), `w_reg -> RAMA..H/WE` 165 (3-bit AND then 124-LUTRAM write enable) |
| leaf reg-reg, worst 200 | +3.670 .. +4.238 | 2.42 / 0.19 ns (93 % route) | 1.0 | 109 / 124 | 24 (LUTRAM WE) | `seg_d_reg -> f_thr_reg srl` 130, `seg_d -> f_inv srl` 12, `f_v_reg -> part_sum_reg/CE` 10, `a_q_reg -> pmem RAM/WE` 6 per RAM cell (A..H), top 8 families shown by bin.py |
| leaf -> `red` (collection), worst 5 | +5.560 | 0.93 / 0.22 ns | 1 | - | 0 | `o_sum_reg -> red_reg` |
The all-path WNS is set by harness artifacts only: a single seed register fanning out to 40 groups (+0.82) and the stimulus `w` AND -> LUTRAM WE (+2.80 from `w` into a leaf, `stim2leaf.rpt`). A real engine registers `pl_we` locally. No leaf path with a BRAM output or select/popcount in the worst 200 (all control SRL / LUTRAM-WE fanout 109-124): the select / popcount datapath is not critical (>= +4.2).

## 4. Why LUT/PE > 2,100 (no RTL change made)
- Select + popcount + lane add = 1,152 + 800 + 192 = ~2,150 logical LUT cells, i.e. ~85-90 % of the PE; this is the structure already in the rd0 prototype (2,029 per PE incl. its own harness).
- The extra over the prototype is the bit-exact machinery: merge adder (tot, ~104 + chain), threshold / offset word table (124 LUTRAM + ~81 SRL + 40 ofs-mux LUT), compare (112) and the wider sequencer (53). These sum to ~400 LUT [E, from the family table; the prototype family split is not available to subtract].
- The select stage costs 2.0 LUT per slot (mux of 8 activation bits by the 3-b shift, XOR, AND). Candidate saving areas (for the PI, not tried): select-stage sharing across lanes, popcount compression (carry-chain / DSP). Not evaluated.

## Superseded runs (harness bug: duplicated code bits, Vivado decloned one B36)
`tau09:/tmp/ckp908/qc18bacc/rd1/{s1,s1b,c200b}` and `tau10:.../rd1/c200` (800 B36, 460.7k LUT, WNS +0.82 .. +1.16, routed 0 errors). Not used for any number above. They could not be stopped (no kill rule); all finished by themselves.

## Rule slips
None found in tool use (no heredocs, rm, mv, kill, git state change). One harness data bug (duplicate stimulus bits) cost two extra runs; the Vivado runs were not retried after death (none died). Live pgids at report time: none (checked tau09/10/17).


Checker note (PI, corrections take precedence over the text above): re-check reproduced the harness and RTL provenance (lpe*.sv = 03292ec), the chain wiring, WNS +0.822 / WHS +0.010, 0 route errors, 0 x 35-447, CLB 62.53 %, 1,000 B36 with DOA_REG = DOB_REG = 1, leaf reg-reg worst +3.670, and single lpe 2,408 LUT. Corrections: the in-context per-PE mean from the PE rows is ~2,309 LUT (the hierarchy children sum 64-72 LUT above their chain parent; 2,296 was parent/5); p4 range 2,239-2,249; chain 11,470-11,480; the harness share (96-163) and the harness-free 2,150-2,250 are estimates; p1 is ~108 LUT above p0/p2/p3 for an unexplained reason; route_status lists 1 net with explicit gaps, not investigated; VERSION is a staging stamp. Gate verdict unchanged: LUT/PE FAIL (2,309 > 2,100, below the 2,500 abandon line), routability PASS.
