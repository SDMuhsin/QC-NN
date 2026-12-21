# L1: qb_act2 line buffers as block RAM (rev-3 design, scenario S-b), RTL + model + tests; no synthesis yet
Base: sign-off RTL 41da222 + P1 order (3a02e91 / 94953c3). Verilator 5.050; no Vivado / tau run in this step.
Delta files (vs main): hw/rtl/{qb_act2,qb_rep,qb_top}.sv, qb_act2_net.sv (regenerated), hw/tb/{gen_act2,gen_act2_s2m}.py,
tb_qb_act2.sv, new tb_qba2_lb.sv, run_tb_lb.sh, run_chip_bench.sh, compile/{supply,test_compile}.py, new compile/rtl_lat.py,
asic/flow/synth/run.sh (act target and the unused QB_ACT_S1M / S2M defines removed), this file.
## Design as built (hw/rtl/qb_act2.sv, qb_rep.sv)
- `qba2_lbb` (one, both contexts): NCP = 5 read copies (relative window slot k = 0..4) x NQ = 4 quarter RAMs `qb_sdp` (512 b x 512 rows,
  16 used) = 20 RAMs = **160 RAMB36 expected** (Vivado mapping unverified). Address {context, row mod 8}; window shift = read-address
  base (vb binary / rcnt int8, `qba2_ctx.rbase`), context select = address bit (`qba2_pm` and its select tree are gone).
- `qb_sdp` (qb_rep.sv): simple dual-port RAM, `ram_style block`, read-first, read data registered twice (DOB_REG = 1); no primitive.
- Write: `qba2_ctx` exports its ev2 event (`qba2_wev_t`) when rdq / sdq are valid (grant + 3); `qba2_lbb` muxes the active context, builds
  the 2048-b write word, registers it (2 replicas), per RAM address + quarter enable (pad line: zero data). Read: per-RAM address
  register `{rctx, rbase + k}`, RAM, one fan-out register per output bit (10,240 FF).
- Arbitration (`qba2_arb`): per port older tile first; map of one context + S of the other: only the older tile's request, one write / cycle.
- Sign-off R10W had QB_ACT_S1M=1 + QB_ACT_S2M (no RPL / S1P / S1T). **S2M: kept, now unconditional**: `qba2_s1r` (128 row-homed S1 regs) and
  `qba2_s2r` are textually unchanged (net file differs by 2 comment lines); only their line-buffer input changed. **S1M=1: replaced**: its
  context pre-mux `qba2_pm` (+ s1c tree) and the flat qba2_s1m path are gone, the context is a RAM address bit; the FF line buffer's window
  shift (`qba2_lb`, 16384 FF, load / shift / write muxes) is now the read-address base; S1 sees the same 5 relative slots (slots 5..7 unused).
  Also removed: LBD = 2 control tree, rdq/sdq delay lines, sel1a/b, RPL / S1P / S1T / S1M = 2 / plain qba2_s1 variants (never in the build).
  `grep -n QB_ACT_S1M|QB_ACT_S2M`: 41da222 qb_act2.sv lines 193-198, 244-245, qb_act2_net.sv 204, 215, 418, 671 (ifdef gates); this tree: none in hw/, fpga/, asic/flow/synth/run.sh.
- Pipeline: issue i -> address regs i+1 -> RAM edges i+1, i+2 -> fan-out reg -> S1 at i+4 (`QBA2_LBD` = 3) -> **D = 2 + AP + LBD + DIST = 7**.
  Write: grant g -> ev2 g+3 -> write-word reg -> RAM write end of g+4. Bench-only taps: qb_top `ae_pic*` delayed LBD - 2, tb_qb_act2 act-side
  pass switch LBD - 1 (with D 7 a new pass can start before the old pass's last act event leaves).

## Latencies (single producer = RTL, compile/rtl_lat.py)
- D = 2 + AP + `QBA2_LBD` + DIST (qb_act2.sv, qb_chip.sv); exporters keep `--lat-d`, the bench $fatals on a mismatch with qb_top D.
- `supply.LAT = rtl_lat.row_lat()` (new `define QBA2_LAT 3` beside QBA2_LBD), `supply.TAIL = 3 + AP` (4). `test_compile.test_latency` pins D, TAIL.
- **LAT = 3, not rev 3's 4**: row-done counters (vdone / wdone, g+4) release an item exactly when the RAM write is readable (read captures
  one edge later). Proof that the value is the RTL's: mutant `QBA2_LAT 4` (model only; RTL unchanged) FAILS the chip bench: img60 `rtl_end 3879
  model 3895 delta -16 ... cycle_mismatch 600 FAIL`, img0 same; reverted. So S-b of rev 3 (4 / 4 / 7) is 3 / 4 / 7.

## Model, E6_s0, val[:100], P1 order (results/p1_order.txt) re-validated at D 7 (accepted, no re-search)
| | free list | static (P1 order) |
|---|---|---|
| D 6 (sign-off RTL) | 3,844.44 | 3,675.44 |
| D 7, LAT 3 (this step) | 3,872.44 (+28.00) | **3,689.44 (+14.00, +0.38 %)** |
Engine emulation 0 mismatches; rev-3 estimate for S-b was +48 (LAT 4).
## Reproducible chip bench: `hw/tb/run_chip_bench.sh <ckpt> <out> <img>...` (D = compile/rtl_lat.py of the tree unless LAT_D is set;
export_top3 `--fc 128 --prm-col --lat-d D`, then `fpga/run.sh rtlsim` = Verilator on qb_chip.f with the FPGA defines, batches of 6).
Exit 0 only if every batch prints `QB_CHIP_TB ... PASS` (seeded: LAT_D=6 on this tree -> exit 1; missing checkpoint -> exit 1). E6_s0 = $CK =
/workspace/archive/tmp_root/qc18b/exc200/E6_s0/best.pt; cwd = repo root; CACHE = activation cache dir.
- New tree (D 7): `CACHE=<dir> ORDER=qc18bacc/results/p1_order.txt qc18bacc/hw/tb/run_chip_bench.sh $CK $O/new6 60 0 61`: 3 x `logits 100/100 err 0
  ... cycle_mismatch 0 PASS` (rtl_end 3696 / 3664 / 3664 = model + 4), `QB_CHIP_TB images 3 done 3 err 0 ... distinct 3 PASS`.
- d6w: same with `$O/neww 3 7 11 19 23 29 31 37 41 47 53 59 67 71 79 83 89 97`: 3 x `QB_CHIP_TB images 6 done 6 err 0 ... distinct 6 PASS`.
- Control = `git archive 41da222 qc18bacc qc18 qc18b qc nn` (the exporter imports those), no ORDER, no rtl_lat there so LAT_D=6:
  `QB_TREE=<archive> LAT_D=6 CACHE=<dir> run_chip_bench.sh $CK $O/ctl6 60 0 61`: 3 x `... err 0 ... cycle_mismatch 0 PASS`
  (rtl_end 3850 / 3818 / 3818 = model + 3), `QB_CHIP_TB images 3 done 3 err 0 ... distinct 3 PASS`.

## Other tests (local)
- `hw/tb/run_tb_lb.sh` (`tb_qba2_lb.sv`): `QB_LB_TB phases 4 requests 400 per context and phase, cycles with both contexts requesting 1031
  (map + S: 1031) err 0 PASS`; mutants QBA2_MUT_ARB (younger first), QBA2_MUT_ARB1 (both granted) FAIL.
- `hw/tb/run_tb_act2.sh` block bench (val 0): `cycle_mismatch 0 errors 0 PASS`. `fpga/test_run.sh` (after the run.sh edit): `failed cases: 0`.
- `CUDA_VISIBLE_DEVICES=0 python3 -m qc18bacc.compile.test_compile /workspace/archive/tmp_root/qc18b/exc200/E6_s0/best.pt
  /workspace/archive/tmp_root/qc18b/exc200/E6_s1/best.pt --n 500 --order-cache <dir>`: `ALL PASS` (latency D 7 / LAT 3 / TAIL 4; order_opt baseline 3,872.44).
- Lint `verilator --lint-only -Wall`: no warning in qba2_lbb / qba2_arb / qb_sdp (old ones remain).
## Open / for the PI
- Vivado: expect 20 x 8 RAMB36 (DOB_REG = 1, read-first, address zero-extended 4 -> 9 b), 10,240 fan-out FF kept (qb_rep keep).
- Dead, to `git rm` at commit (nothing live references them): hw/tb/gen_act2_s1p.py, gen_act2_s1t.py, qb_act2_s1p_pj.txt,
  qb_act2_s1t_grp.txt, asic/flow/synth/{act_blk.f, act_dc_hook.tcl, act_pt_classes.tcl}. Also orphaned by the removed `act` target: asic/flow/
  blocks/act/*, signoff/pt/act_blk.tcl, common/act_chain.tcl; stale comments in deploy.sh, icc2/init.tcl, col/io_budget.tcl, flow/README.md.
