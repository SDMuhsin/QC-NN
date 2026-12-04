# qc18bacc FPGA track

FPGA implementation of the qc18bacc 1-bit-activation QC ResNet-18 accelerator, the sibling of the ASIC track in
`../asic/` (TSMC 65 nm flow `asic/flow/`, memory-macro mapping `asic/tech/`).  Both tracks share the RTL and benches in
`../hw/` (`hw/rtl/`, `hw/tb/`): this track imports `hw/rtl` through file lists relative to this directory and never
copies or forks it; FPGA-specific files (memory mapping, constraints, build scripts) live here only.

## Files

| file | contents |
|---|---|
| `run.sh` | single entry: `run.sh synth <dir> <part> [period]`, `run.sh impl <dir> <period>`, `run.sh power <dir> <dcp> <period> [saif]`, `run.sh srcs <dir>` (refused next to a `synth.dcp.src`), `run.sh check <dir>` (verify every record `<dir>/*.src` / `*.ok` and re-hash every out file, e.g. all `rpt/power_*`), `run.sh verdict <synth dir> <impl dir> <sim dir> <power dir>` (below) (Vivado batch, logs / reports in `<dir>`); `run.sh rtlsim` / `run.sh sim` (equivalence, below); `saif_prep`: a bench SAIF as read_saif reads it (DUT instance check, time base scaled from the bench clock to `<period>`, fails on `(null)`-named entries and on unbalanced / truncated parentheses; never in place); `impl` gate: `QB_FPGA_IMPL_PASS` or `QB_FPGA_IMPL_FAIL <reasons>` (route WNS / WHS >= 0; 0 unrouted, routing / DRC errors, latches, black boxes, route WPWS >= 0, check_timing no_clock / constant_clock / pulse_width_clock / unconstrained endpoints / loops / latch_loops / multiple_clock / generated_clocks / unexpandable_clocks (when the report lists it; Vivado 2024.2 does not) / no_input_delay / no_output_delay / partial_output_delay all 0; partial_input_delay is listed only: the port budget of `clk.xdc` is max-only by design), exit non-zero on FAIL; provenance (below); each step first deletes its own outputs and those of the steps that read them (`synth`: all; `impl`: route + power), before any check |
| `flow.tcl` | non-project Vivado flow, out of context (no package pins): synth_design (keeps equivalent registers: the RTL's per-PE / per-group copies); optional per-PE floorplan (`QB_FPGA_FLOOR=pe`, `floor_pe.tcl`) / opt (fanout replication above 512 loads) / place / phys_opt (AggressiveFanoutOpt) / route / post-route phys_opt; reports + `QB_FPGA_*` check lines; `netlist` step: functional simulation netlist of the routed design (`route.dcp`); `power` step: report_power vectorless and SAIF-annotated (`QB_FPGA_POWER` total / dynamic / static W, confidence, nets matched (`run.sh power` with a SAIF fails unless confidence High and >= 90 % of the design nets matched; vectorless is not gated); `QB_FPGA_POWER_CONF` items below High with their reason) |
| `floor_pe.tcl` | opt-in per-PE floorplan (`QB_FPGA_FLOOR=pe` for `run.sh impl`; default `off`: unchanged flow), applied by `flow.tcl` after link, before opt / place: the 128 PE cells (`qbc_pe`, `.../g_r[r].g_c[c].u_pe`, found in the linked design; fails unless 16 x 8 distinct (row, col)) each get a NON-exclusive, hard (`IS_SOFT` false: Vivado 2024.2 creates pblocks soft) pblock `pe_r<r>_c<c>` of 12 x 44 SLICE sites (SLICEL + SLICEM; the PE has no LUTRAM / SRL / DSP / BRAM); column c = a block of 8 x 2 PEs (row r at (r % 8, r / 8)), the 8 blocks 2 across x 4 down from SLICE_X0Y0 (X0-191, Y0-351).  Fails unless every rectangle holds all its 528 SLICE sites ([M] xcvu23p: 528 each; BRAM / DSP / URAM columns cross some rectangles physically, not in the SLICE grid).  Lines `QB_FPGA_FLOOR pe pblocks 128 cells <n> sites <n>` and, after placement, `QB_FPGA_FLOOR_UTIL` (min / max of the CLB row of `report_utilization -pblocks`: Util%, which counts the non-assigned logic placed inside, and own % = the PE's own slices; `rpt/place_util_pblocks.rpt`).  Why: the placer smears each PE over ~5 vertical clusters (median sigma Y 94 slices), ~74 % of the long vertical row crossings |
| `qb_chip.f` | file list of top `qb_chip`: the ASIC chip build's RTL and defines (`../asic/tech/qb_chip_tech_r5e.f` + the chip defines of `../asic/flow/synth/run.sh chip`), memories from `mem/` |
| `clk.xdc` | timing constraints, read unmanaged: the clock and the port paths (out of context: `set_max_delay -datapath_only` `QB_FPGA_IO` x period from every input / to every output port; no hold check at ports) |
| `mem/qb_mem_fpga.sv` | `qbt_rfsp` / `qbt_rf2p` for the FPGA (as `asic/tech/qb_mem_tech.sv` for the ASIC): 1RW stores in block RAM (FC store in UltraRAM), the bit-masked 1R1W stores S / B in distributed RAM |

## Netlist equivalence (image to logits)

The routed netlist (what `opt_design`, `place_design`, `phys_opt_design` and `route_design` made of the synthesis) is checked against the RTL with the shared bit-exact bench `../hw/tb/tb_qb_chip.sv` (vectors of
`../hw/tb/export_top3.py`: `prog` dir + per-image `img.txt`, `logits.txt`, `sched.txt`); nothing of `hw/tb` is copied.

```
run.sh rtlsim <dir> <prog> <img>...   # reference: hw/tb/run_tb_chip.sh (Verilator) on the RTL + defines of qb_chip.f
run.sh sim    <dir> <prog> <img>...   # <dir>/route.dcp -> qb_chip_funcsim.v (write_verilog -mode funcsim) -> VCS (or xsim); after impl
```

* `rtlsim` and `sim` refuse two image dirs with the same `img.txt` (md5) and a dir without one: image `i >= 1` is written through the narrow port while image `i - 1` computes; when those writes are lost the buffer keeps the previous image, which with equal images leaves logits and timing unchanged.
* `rtlsim` builds with `run_tb_chip.sh` (defines of `<dir>/rtlsim/srcs.tcl` of the current tree, `mem/qb_mem_fpga.sv` as extra Verilator source; it
  checks that the script's `hw/rtl` list is the one of `srcs.tcl`); PASS = logits of every image equal `logits.txt`,
  every tile end cycle-exact vs `sched.txt` (a missing `sched.txt` is an error); needs at least one image, the bench's exit status 0 and its PASS
  line for as many images as given; when `<dir>` holds a `synth.dcp` (or its record), its `synth.dcp.src` must pass the provenance check.  All outputs are in `<dir>/rtlsim`
  (`sim_chip_fpga_rtl.log`, `logits_img<i>_fpga_rtl.txt`): runs of other `<dir>`s on the same `prog` do not share them.
* `sim` needs, in `<dir>`, `synth.dcp`, `synth.dcp.src`, `srcs.tcl` (of `synth`) and `route.dcp`, `route.dcp.src` (of the PASS `impl`), copies of those dirs' files are fine: it can only start after `impl`.  It writes the funcsim netlist of `route.dcp` (once per `route.dcp`: `qb_chip_funcsim.v.src`, `in route.dcp`; there is no GLS of the synthesis netlist), compiles the bench with the defines of
  `<dir>/srcs.tcl` (an input of `synth.dcp.src`: those `synth` read) and simulates bench + netlist + `glbl` on the UNISIM models of the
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
  `QBT_VSAIF` hook; the `QB_CHIP_VSAIF` line of `sim.log` gives the cycle window.  Only a PASS run leaves it, with its
  record `<file>.ok` (`in` the `route.dcp` and the netlist; `power` and `verdict` need the SAIF of the `route.dcp` they report); `run.sh power` reads it through `saif_prep`, which fails on a `(null)` name: Vivado names an unnamed scope with declarations `(null)` in the netlist,
  so the shared RTL labels every such block (generate and procedural `begin : <label>`).

## Provenance

One key, `prov_key` (run.sh header): md5 of the content of every file the flow and bench read from the tree (all of
`fpga/`, `hw/rtl/`, `hw/tb/`, every `$HERE/<file>` named in `run.sh` / `run_tb_chip.sh`, every file list and source
`qb_chip.f` reaches), the part, the period of the writing step, the `QB_FPGA_IO` port budget (synth and impl records; `impl` refuses another value than the one `synth.dcp` was made with), the `QB_FPGA_FLOOR` floorplan (impl record; `power.src` takes that of its `route.dcp.src`; `-` in the others), the Vivado version and the absolute tree path (`__pycache__/`, `*.pyc`, `*.swp`, `*~` are not read).  Every
artifact has a record (`synth.dcp.src`, `route.dcp.src`, `qb_chip_funcsim.v.src`, `<saif>.ok`, `power.src`): key, part,
period, io, floor, md5 of the artifact (`out`) and of its direct inputs (`in`).  Every consumer (`impl`, `sim`, `power`, `rtlsim`,
`check`) checks the artifact md5 and its input md5s (content, not paths: copies between dirs are accepted, between hosts only at the same absolute tree path, which is in the key) and the key against the invoking tree with the record's part and period (part from `synth`; period of
the step that wrote the record, so an impl period other than the synth period is accepted).  Editing any covered file
(this README included) invalidates the records: re-run from `synth`.

Done verdict: `run.sh verdict <synth dir> <impl dir> <sim dir> <power dir>` prints `QB_FPGA_VERDICT PASS` only if every record of the four dirs passes `check`; the impl and sim dirs hold the synth dir's `synth.dcp` (md5); the impl gate of `impl.log` passes; the SAIF record of the sim dir (the SAIF `power.src` names) is a GLS PASS of that `synth.dcp` with at least 3 images; `power.src` names the `route.dcp` of the impl dir; the power is SAIF mode, confidence High, >= 90 % nets matched; QB_FPGA_IO and period agree across synth, impl and power; QB_FPGA_FLOOR agrees across impl and power. Otherwise `QB_FPGA_VERDICT FAIL <reasons>` (exit 1): a power report of an older route fails by construction.

Status (of the commit that last changed this section): **xcvu23p-vsva1365-2-e, 10 ns**, one run (synth, impl, sim, power from the same synth.dcp):
* `impl` PASS: WNS +0.141, WHS +0.003, WPWS 4.300; 0 unrouted / routing errors / DRC errors.
* `sim` (GLS) PASS on 3 / 3 images.
* `power`, SAIF: **10.829 W** (dynamic 8.874, static 1.955), confidence High, nets matched 1160305 / 1219176.

Tests of the shell logic (fake vivado / vcs / verilator; seeded faults must be refused, known-good cases accepted): `test_run.sh [<qc18bacc root>]`;
with `QB_TEST_PROG` / `QB_TEST_IMG` (vectors of `export_top3.py`) also the real-bench cases.
