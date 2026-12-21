# L1: qb_act2 line buffers off flip-flops: block RAM (3f658be, 7 ns route FAILED) -> distributed (LUT) RAM (this step)
Base: sign-off RTL 41da222 + P1 order. Verilator 5.050; Vivado only for the step-0 gate (synthesis of one array, tau17).
Delta files (vs 41da222): hw/rtl/{qb_act2,qb_rep,qb_top}.sv, qb_act2_net.sv (regenerated), hw/tb/{gen_act2,gen_act2_s2m}.py,
tb_qb_act2.sv, new tb_qba2_lb.sv, run_tb_lb.sh, run_chip_bench.sh, compile/{supply,test_compile}.py, new compile/rtl_lat.py, this file.
## Why the block-RAM version was replaced (measured, whole-chip 7 ns route of 3f658be)
WNS -0.771, router warning 35-447 (congestion). RAMB36 sit in fixed columns: the 20 logical RAMs spread over 2-6 clock regions each, so
the line-buffer nets became long (LONG nodes of the lbb families ~8 k as flip-flops -> ~64 k), while a flip-flop line buffer is placed
at the centroid of its readers. Block RAM saved 45 k LUT but its wire demand is the problem, so the storage must stay where the readers are.
## Design as built (hw/rtl/qb_act2.sv `qba2_lbb`, qb_rep.sv `qb_lram`)
- `qb_lram` (replaces `qb_sdp`, removed): W-lane distributed RAM, 16 words (address {context, row mod 8}), 1 write port, NR = 5 asynchronous
  read ports (= the 5 relative window slots), an output register per read port, read-first. Same slice group for all 5 copies of a bit.
- `qba2_lbb`: NG = 64 groups x NL = 32 lanes (2,048 bit positions), each group one `qb_lram`; write word registered once (one sink per bit);
  write address / enable and the read address `{rctx, rbase + k}` as one qb_rep copy per group (keep); then the fan-out register per output bit.
- Unchanged: ports, arbiter `qba2_arb`, S1 / S2 (`qba2_s1r`, `qba2_s2r`), the 5-slot window, the write timing (RAM write at the end of g+4).
- Pipeline: issue i -> address regs i+1 -> asynchronous read + RAM output register (same sample edge as the block RAM's first register)
  -> fan-out reg -> S1 at i+3 (`QBA2_LBD` = 2) -> **D = 2 + AP + LBD + DIST = 6**. LAT = 3 (`QBA2_LAT`), TAIL = 4, all read from the RTL (compile/rtl_lat.py).
  Bench-only taps: qb_top `ae_pic*` delayed LBD - 2 (0), tb_qb_act2 act-side pass switch LBD - 1.
- Removed earlier (kept removed): qba2_pm context pre-mux, FF window shift `qba2_lb`, RPL / S1P / S1T / S1M variants.
## Step 0 (gate, one array alone: 1,024 lanes x 2 b = 64 x 32 b, 1 W + 5 R, 7 ns OOC, xcvu23p-vsva1365-2-e, `synth_design -keep_equivalent_registers`)
`LUT as Memory 6400` (6.25 / lane; gate <= 8,192), CLB LUTs 6400 (gate <= 12 k; LUT as Logic 0), CLB Registers 13,888, Block RAM 0,
primitives RAMD32 10,880 + RAMS32 1,920 (5.7 : 1, i.e. multi-port memories, not 1 : 1 X1D pairs). RAM32M16 packing happens at placement (not seen at synth).
## Latencies and model (E6_s0, val[:100], P1 order results/p1_order.txt accepted at D 6, no re-search)
| | free list | static (P1 order) |
|---|---|---|
| D 6 (41da222, block 3f658be D 7: 3,872.44 / 3,689.44) | 3,844.44 | 3,675.44 |
| D 6, LAT 3 (this step, `order_opt --lat-d 6 --start p1_order.txt --seconds 0`) | 3,844.44 | **3,675.44 (= P1)** |
## Tests (this tree, all PASS)
- Chip bench, E6_s0, `CACHE=<dir> ORDER=qc18bacc/results/p1_order.txt qc18bacc/hw/tb/run_chip_bench.sh $CK $O/d6 60 0 61`: 3 x `logits 100/100 err 0
  ... cycle_mismatch 0 PASS` (rtl_end 3681 / 3649 / 3649 = model + 3), `QB_CHIP_TB images 3 done 3 err 0 ... distinct 3 PASS`.
  d6w: same with `$O/d6w 3 7 11 19 23 29 31 37 41 47 53 59 67 71 79 83 89 97`: 3 x `QB_CHIP_TB images 6 done 6 err 0 ... PASS`.
  CK = /workspace/archive/tmp_root/qc18b/exc200/E6_s0/best.pt (the D 7 mutant `QBA2_LAT 4` of 3f658be failed the bench: LAT is the RTL's).
- `hw/tb/run_tb_lb.sh`: `QB_LB_TB phases 4 ... err 0 PASS` (incl. read-during-write: old word read first, then new); mutants (`QBL_TAG=_m QBL_DEFS=-DQBA2_MUT_ARB` / `-DQBA2_MUT_ARB1` / `-DQBA2_MUT_WF`) print ERR / FAIL.
- `hw/tb/run_tb_act2.sh` build / run on `export_act2.py` img 0: `cycle_mismatch 0 errors 0 PASS`. `fpga/test_run.sh`: `failed cases: 0`.
- `CUDA_VISIBLE_DEVICES=0 python3 -m qc18bacc.compile.test_compile $CK_s0 $CK_s1 --n 500 --order-cache <dir>`: `ALL PASS`
  (latency D 6 / LAT 3 / TAIL 4; order_opt baseline 3,844.44).
- Lint `verilator --lint-only -Wall --top-module qba2_lbb qb_rep.sv qb_act2.sv`: only the old warnings (DECLFILENAME, qb_rep rst_n unused).
## Open / for the PI
- Whole-chip route not run. Falsifiable prediction (design study l1_retry): lbb families LONG <= 15 k, no 35-447, WNS >= 0 at 7 ns, LUT about +5-8 k vs 3f658be.
  If lbb LONG stays > 25 k or WNS < 0, revert to 41da222 (FF line buffers).
