# qc18bacc FPGA track

FPGA implementation of the qc18bacc 1-bit-activation QC ResNet-18 accelerator, the sibling of the ASIC track in
`../asic/` (TSMC 65 nm flow `asic/flow/`, memory-macro mapping `asic/tech/`).  Both tracks share the RTL and benches in
`../hw/` (`hw/rtl/`, `hw/tb/`): this track imports `hw/rtl` through file lists relative to this directory and never
copies or forks it; FPGA-specific files (memory mapping, constraints, build scripts) live here only.

## Files

| file | contents |
|---|---|
| `run.sh` | single entry: `run.sh synth <dir> <part> [period]`, `run.sh impl <dir> <period>`, `run.sh power <dir> <dcp> <period> [saif]`, `run.sh srcs <dir>` (Vivado batch, logs / reports in `<dir>`); `run.sh rtlsim` / `run.sh sim` (equivalence, below); `saif_prep`: a bench SAIF as read_saif reads it (DUT instance check, time base scaled from the bench clock to `<period>`, fails on `(null)`-named entries and on unbalanced / truncated parentheses; never in place); `impl` gate: `QB_FPGA_IMPL_PASS` or `QB_FPGA_IMPL_FAIL <reasons>` (route WNS / WHS >= 0; 0 unrouted, routing / DRC errors, latches, black boxes, route WPWS >= 0, check_timing no_clock / unconstrained endpoints / loops / latch_loops / multiple_clock / no_input_delay / no_output_delay / partial_output_delay all 0; partial_input_delay is listed only: the port budget of `clk.xdc` is max-only by design), exit non-zero on FAIL; `impl`, `sim`, `power` and `rtlsim` refuse a `synth.dcp` of other sources than those of the tree whose `run.sh` runs (srcs regenerated in `<dir>/.now`); `synth` deletes the outputs of all later steps (`impl`, `power`, `sim`, `rtlsim`), `impl` those of `power` |
| `flow.tcl` | non-project Vivado flow, out of context (no package pins): synth_design (keeps equivalent registers: the RTL's per-PE / per-group copies); opt (fanout replication above 512 loads) / place / phys_opt (AggressiveFanoutOpt) / route / post-route phys_opt; reports + `QB_FPGA_*` check lines; `netlist` step: functional simulation netlist of `synth.dcp`; `power` step: report_power vectorless and SAIF-annotated (`QB_FPGA_POWER` total / dynamic / static W, confidence, nets matched (`run.sh power` with a SAIF fails unless confidence High and >= 90 % of the design nets matched; vectorless is not gated); `QB_FPGA_POWER_CONF` items below High with their reason) |
| `qb_chip.f` | file list of top `qb_chip`: the ASIC chip build's RTL and defines (`../asic/tech/qb_chip_tech_r5e.f` + the chip defines of `../asic/flow/synth/run.sh chip`), memories from `mem/` |
| `clk.xdc` | timing constraints, read unmanaged: the clock and the port paths (out of context: `set_max_delay -datapath_only` `QB_FPGA_IO` x period from every input / to every output port; no hold check at ports) |
| `mem/qb_mem_fpga.sv` | `qbt_rfsp` / `qbt_rf2p` for the FPGA (as `asic/tech/qb_mem_tech.sv` for the ASIC): 1RW stores in block RAM (FC store in UltraRAM), the bit-masked 1R1W stores S / B in distributed RAM |

## Netlist equivalence (image to logits)

The synthesised netlist is checked against the RTL with the shared bit-exact bench `../hw/tb/tb_qb_chip.sv` (vectors of
`../hw/tb/export_top3.py`: `prog` dir + per-image `img.txt`, `logits.txt`, `sched.txt`); nothing of `hw/tb` is copied.

```
run.sh rtlsim <dir> <prog> <img>...   # reference: hw/tb/run_tb_chip.sh (Verilator) on the RTL + defines of qb_chip.f
run.sh sim    <dir> <prog> <img>...   # <dir>/synth.dcp -> qb_chip_funcsim.v (write_verilog -mode funcsim) -> VCS (or xsim)
```

* `rtlsim` builds with `run_tb_chip.sh` (defines of `<dir>/rtlsim/srcs.tcl` of the current tree, `mem/qb_mem_fpga.sv` as extra Verilator source; it
  checks that the script's `hw/rtl` list is the one of `srcs.tcl`); PASS = logits of every image equal `logits.txt`,
  every tile end cycle-exact vs `sched.txt` (a missing `sched.txt` is an error); needs at least one image, the bench's exit status 0 and its PASS
  line for as many images as given; refused when `<dir>` holds a `synth.dcp` of other sources or a `synth.dcp` without `synth.dcp.src`.  All outputs are in `<dir>/rtlsim`
  (`sim_chip_fpga_rtl.log`, `logits_img<i>_fpga_rtl.txt`): runs of other `<dir>`s on the same `prog` do not share them.
* `sim` writes the netlist (once per `synth.dcp`: `qb_chip_funcsim.v.src`, md5 of the `synth.dcp` it came from), compiles
  the bench with the defines of the `srcs.tcl` of this tree, which equal those `synth` read (`synth.dcp.src`: md5 of `synth.dcp` and of the sources = `srcs.tcl` text
  + the content of every file it names; `impl`, `sim`, `power` and `rtlsim` regenerate this tree's `srcs.tcl` and refuse other sources, e.g. another commit deployed to the same paths or another tree) and simulates bench + netlist + `glbl` on the UNISIM models of the
  Vivado install (`$XILINX_VIVADO/data/verilog/src`) in `<dir>/<simulator>`, simulator `QB_FPGA_SIM`:
  `vcs` (default; `QB_VCS_HOME`, licence from the environment, e.g. `SNPSLMD_LICENSE_FILE`): `vcs -full64 -sverilog
  -timescale=1us/1ps +define+<srcs.tcl defines>+QBT_GLS -y <unisims> +libext+.v -top tb_qb_chip -top glbl +nospecify
  +notimingcheck -j$QB_FPGA_JOBS $QB_FPGA_VCS`, then `simv`; `xsim`: `xvlog` / `xelab -L unisims_ver` (`QB_FPGA_XELAB`
  replaces the default `-mt off`).  The bench runs in its gate-level mode (`QBT_GLS`: ports only, no internal tile-end
  taps), so PASS = every logit of every image equal `logits.txt`, `err` never set, no timeout; logits in
  `<dir>/<simulator>/logits_img<i>_fpga_net.txt`, log `<dir>/<simulator>/sim.log`.  The bench (no timescale of its own) gets a 1 us
  time unit, so glbl's 100 ns power-on GSR (register INIT values) ends long before its first clock edge and host write
  (with 1 ns the GSR would swallow the first writes).
* `QB_FPGA_SAIF=<file>` (vcs, at least 3 images): SAIF of the DUT instance `tb_qb_chip.dut` (instance names of the
  netlist's `qb_chip`) over the inference window of image 1, [go of image 1, go of image 2), by the bench's
  `QBT_VSAIF` hook; the `QB_CHIP_VSAIF` line of `sim.log` gives the cycle window.  Only a PASS run leaves it, with
  `<file>.ok` (the PASS line, md5 of the netlist's `synth.dcp` and of the SAIF); `run.sh power` refuses a SAIF without a matching
  `.ok` (same SAIF, `synth.dcp` next to its dcp), and a dcp other than a fully routed `route.dcp` of a PASS `impl` from that
  `synth.dcp` (`route.dcp.src`: md5 of both; `synth` deletes a stale `place.dcp` / `route.dcp`), and reads it through `saif_prep`, which fails on a `(null)` name: Vivado names an unnamed scope with declarations `(null)` in the netlist,
  so the shared RTL labels every such block (generate and procedural `begin : <label>`).

Status (2026-12-03; s0 images, val 60 first; executed ops 2 x 119.87 M MAC per image).  Primary: **xcvu23p-vsva1365-2-e
(one SLR), 10 ns (100 MHz), commit 7840a1c**, one run (synth, impl, sim, power from the same synth.dcp):
* `impl` PASS: WNS +0.004, WHS +0.010; 0 unrouted (+ the OOC clock net), 0 routing / DRC errors, 0 latches, 0 black
  boxes; check_timing no_clock 0, unconstrained endpoints 0.
* `sim` PASS on 3 / 3 images: 100 / 100 logits each, idx_err 0, extra 0; ends +3780 / +3748 / +3788 = `rtlsim`.
* `power`, SAIF of image val 0 (cycles 3780..7528): **10.672 W** (dynamic 8.722, static 1.950), confidence **High**,
  design nets matched 95 % (1101349 / 1160204; unmatched = internal nets of LUTRAM macros, one primitive in the
  functional netlist); vectorless 14.736 W (Medium).
* 3748 cycles / image -> 26 681 images/s, 6.40 TOPS executed, **0.60 TOPS/W**.
xcvu9p-flga2104-2-e (3 SLRs, commit 7afc591): 15 ns PASS (WNS +0.138), sim 3 / 3 PASS, SAIF power 8.363 W (High);
10-12 ns fail (12 ns -0.461): the core (about 525K LUT cells) exceeds one SLR (394K LUT), the PE array is split and its
shadow-shift / activation buses need 11-12K SLLs per boundary.  xcvu23p at 15 ns: -0.330 (Vivado gates BUFGCE
insertion and fanout replication on the post-place slack estimate, +0.50 at 15 ns; done at 10 ns).

Tests of the shell logic (fake vivado / vcs / verilator; seeded faults must be refused, known-good cases accepted): `test_run.sh [<qc18bacc root>]`;
with `QB_TEST_PROG` / `QB_TEST_IMG` (vectors of `export_top3.py`) also the real-bench cases.
