# qc18bacc FPGA track

FPGA implementation of the qc18bacc 1-bit-activation QC ResNet-18 accelerator, the sibling of the ASIC track in
`../asic/` (TSMC 65 nm flow `asic/flow/`, memory-macro mapping `asic/tech/`).  Both tracks share the RTL and benches in
`../hw/` (`hw/rtl/`, `hw/tb/`): this track imports `hw/rtl` through file lists relative to this directory and never
copies or forks it; FPGA-specific files (memory mapping, constraints, build scripts) live here only.

## Files

| file | contents |
|---|---|
| `run.sh` | single entry: `run.sh synth <dir> <part> [period]`, `run.sh impl <dir> <period>`, `run.sh power <dir> <dcp> <period> [saif]`, `run.sh srcs <dir>` (refused next to a `synth.dcp.src`), `run.sh check <dir>` (verify every record `<dir>/*.src` / `*.ok` and re-hash every out file, e.g. all `rpt/power_*`), `run.sh verdict <synth dir> <impl dir> <sim dir> <power dir>` (below), `run.sh vectors` / `run.sh vecs` (sealed vectors of a described design, below) (Vivado batch, logs / reports in `<dir>`); `run.sh rtlsim` / `run.sh sim` (equivalence, below); `saif_prep`: a bench SAIF as read_saif reads it (DUT instance check, time base scaled from the bench clock to `<period>`, fails on `(null)`-named entries and on unbalanced / truncated parentheses; never in place); `impl` gate: `QB_FPGA_IMPL_PASS` or `QB_FPGA_IMPL_FAIL <reasons>` (route WNS / WHS >= 0; 0 unrouted, routing / DRC errors, latches, black boxes, route WPWS >= 0, check_timing no_clock / constant_clock / pulse_width_clock / unconstrained endpoints / loops / latch_loops / multiple_clock / generated_clocks / unexpandable_clocks (when the report lists it; Vivado 2024.2 does not) / no_input_delay / no_output_delay / partial_output_delay all 0; partial_input_delay is listed only: the port budget of `clk.xdc` is max-only by design), exit non-zero on FAIL; provenance (below); each step first deletes its own outputs and those of the steps that read them (`synth`: all; `impl`: route + power), before any check |
| `flow.tcl` | non-project Vivado flow, out of context (no package pins): synth_design (keeps equivalent registers: the RTL's per-PE / per-group copies); opt (fanout replication above 512 loads) / place / phys_opt (AggressiveFanoutOpt) / route / post-route phys_opt; reports + `QB_FPGA_*` check lines; `netlist` step: functional simulation netlist of the routed design (`route.dcp`); `power` step: report_power vectorless and SAIF-annotated (`QB_FPGA_POWER` total / dynamic / static W, confidence, nets matched (`run.sh power` with a SAIF fails unless confidence High and >= 90 % of the design nets matched; vectorless is not gated); `QB_FPGA_POWER_CONF` items below High with their reason) |
| `qb_chip.f` | file list of top `qb_chip`: the ASIC chip build's RTL and defines (`../asic/tech/qb_chip_tech_r5e.f` + the chip defines of `../asic/flow/synth/run.sh chip`), memories from `mem/` |
| `clk.xdc` | timing constraints, read unmanaged: the clock and the port paths (out of context: `set_max_delay -datapath_only` `QB_FPGA_IO` x period from every input / to every output port; no hold check at ports) |
| `mem/qb_mem_fpga.sv` | `qbt_rfsp` / `qbt_rf2p` for the FPGA (as `asic/tech/qb_mem_tech.sv` for the ASIC): 1RW stores in block RAM (FC store in UltraRAM), the bit-masked 1R1W stores S / B in block RAM (two copies, read-modify-write with forwarding) |

## Netlist equivalence (image to logits)

The routed netlist (what `opt_design`, `place_design`, `phys_opt_design` and `route_design` made of the synthesis) is checked against the RTL with the shared bit-exact bench `../hw/tb/tb_qb_chip.sv` (vectors of
`../hw/tb/export_top3.py RUN/best.pt OUT --cache DIR --images I0 I1 I2 --fc 128 --prm-col --lat-d D`; `--fc 128 --prm-col` match this flow's
defines QB_HEAD_FW=128 / QB_PRM_COL=1: `prog` dir + per-image `img.txt`, `logits.txt`, `sched.txt`); nothing of `hw/tb` is copied.
The vectors hold the write-back latency they were built for (`prog/lat.txt`, `sched.txt` `D` line); the bench refuses (`$fatal`) a value other than the DUT's `qb_top` `D` (its only producer) and names the DUT's value to re-export with (`rtlsim`; the netlist `sim` has no `D` and checks `lat.txt` against every `sched.txt`).

```
run.sh rtlsim <dir> <prog> <img>...   # reference: hw/tb/run_tb_chip.sh (Verilator) on the RTL + defines of qb_chip.f
run.sh sim    <dir> <prog> <img>...   # <dir>/route.dcp -> qb_chip_funcsim.v (write_verilog -mode funcsim) -> VCS (or xsim); after impl
```

* The bench refuses (`$fatal`) two images with equal `img.txt` words or equal `logits.txt`, on the data it loaded (`../hw/tb/tb_qb_chip.sv` header) and prints `distinct <N>` on its PASS line, which `rtlsim`, `sim` and the verdict require (an older bench never passes): image `i >= 1` is written through the narrow port while image `i - 1` computes; when those writes are lost the buffer keeps the previous image, which with equal logits leaves logits and timing unchanged.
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
* `QB_FPGA_SIMV` (vcs, optional): run options of `simv`, space separated, e.g. `-fgp=num_threads:7` (with `QB_FPGA_VCS=-fgp`),
  baked into the runner in front of the plusargs; unset = the runner is unchanged, with `xsim` it is refused.  With `QB_FPGA_VCS`
  or `QB_FPGA_SIMV` non-empty, `sim.log` starts each run with `QB_FPGA_SIM_OPTS compile '<QB_FPGA_VCS>' run '<QB_FPGA_SIMV>'`.
* `QB_FPGA_SAIF=<file>` (vcs, at least 3 images): SAIF of the DUT instance `tb_qb_chip.dut` (instance names of the
  netlist's `qb_chip`) over the inference window of image 1, [go of image 1, go of image 2), by the bench's
  `QBT_VSAIF` hook; the `QB_CHIP_VSAIF` line of `sim.log` gives the cycle window.  Only a PASS run leaves it, with its
  record `<file>.ok` (`in` the `route.dcp` and the netlist; `power` and `verdict` need the SAIF of the `route.dcp` they report); `run.sh power` reads it through `saif_prep`, which fails on a `(null)` name: Vivado names an unnamed scope with declarations `(null)` in the netlist,
  so the shared RTL labels every such block (generate and procedural `begin : <label>`).  `<file>` must be a `<name>.saif`
  (its realpath), not `power.saif` (the output of `power`) and not a directory.  Every refusal of `sim` that needs no
  simulation (arguments, this name, vcs and 3 images for a SAIF, options, sealed vectors) comes before anything is deleted:
  a refused call leaves `<dir>` (and an earlier SAIF with its record) as it was.

## Provenance

One key, `prov_key` (run.sh header): md5 of the content of every file the flow and bench read from the tree (all of
`fpga/`, `hw/rtl/`, `hw/tb/`, every `$HERE/<file>` named in `run.sh` / `run_tb_chip.sh`, every file list and source
`qb_chip.f` reaches), the part, the period of the writing step, the `QB_FPGA_IO` port budget (a number, 0 < io <= 1, normalised like the period: `.5` is `0.5`, anything else is refused; synth and impl records; `impl` refuses another value than the one `synth.dcp` was made with), the Vivado version and the absolute tree path (`__pycache__/`, `*.pyc`, `*.swp`, `*~` are not read).  Every
artifact has a record (`synth.dcp.src`, `route.dcp.src`, `qb_chip_funcsim.v.src`, `<saif>.ok`, `power.src`): key, part,
period, md5 of the artifact (`out`) and of its direct inputs (`in`).  Every consumer (`impl`, `sim`, `power`, `rtlsim`,
`check`) checks the artifact md5 and its input md5s (content, not paths: copies between dirs are accepted, between hosts only at the same absolute tree path, which is in the key) and the key against the invoking tree with the record's part and period (part from `synth`; period of
the step that wrote the record, so an impl period other than the synth period is accepted).  Editing any covered file
(this README included) invalidates the records: re-run from `synth`.

Done verdict: `run.sh verdict <synth dir> <impl dir> <sim dir> <power dir>` prints `QB_FPGA_VERDICT PASS part <p> period <ns> io <io>` only if every record of the four dirs passes `check`; the impl and sim dirs hold the synth dir's `synth.dcp` (md5); the impl gate of `impl.log` passes; the SAIF record of the sim dir (the SAIF `power.src` names) is a GLS PASS of that `synth.dcp` with at least 3 distinct images; `power.src` names the `route.dcp` of the impl dir; the power is SAIF mode, confidence High, >= 90 % nets matched; QB_FPGA_IO and period agree across synth, impl and power. Otherwise `QB_FPGA_VERDICT FAIL <reasons>` (exit 1): a power report of an older route fails by construction.

Status (of the commit that last changed this section): **xcvu23p-vsva1365-2-e, 7 ns (143 MHz)**, verdict PASS on 41da222 (synth, impl, sim, power from one synth.dcp, synthesised at 7 ns; latency D 6, vectors exported with `--lat-d 6`):
* `verdict`: `QB_FPGA_VERDICT PASS part xcvu23p-vsva1365-2-e period 7 io 0.5`.
* `impl` PASS: WNS +0.010, WHS +0.009; 0 unrouted / routing errors / DRC errors; no Route 35-447; CLB 86.9 %, LUT 59.1 %.
  The margin is within the run-to-run band: the 8 ns route of the same synth.dcp hit Route 35-447 (congestion) and WNS -0.600.
* `sim` (GLS of the routed netlist) PASS on 3 / 3 images, distinct 3.
* `power`, SAIF: **14.315 W** (dynamic 12.251, static 2.064), confidence High, nets matched 1181368 / 1182561.
Paper claims, caveats and evidence: `../results/fpga_7ns.md`.
Earlier: 8 ns (125 MHz) verdict PASS on edeb85c (WNS +0.169, SAIF 12.823 W).

## Other designs (QB_FPGA_DESIGN)

`QB_FPGA_DESIGN=<description file>` runs every step on another design with the same flow, gates and verdict; unset, the
design is `qb_chip` exactly as above.  The description (e.g. `../../fp16acc/fpga/qf_chip.design`; parsed by `design_load`
in `run.sh`) has one `<key> <value>` per line (`#` comment lines; paths relative to the file):

| key | meaning |
|---|---|
| `top`, `flist` | synth top and file list (required; syntax of `qb_chip.f`) |
| `defines` | `+define+A[=v]+...` appended to the file list's defines (optional) |
| `name` | artifact name: netlist `<name>_funcsim.v` and its record (default: `top`) |
| `tb`, `tb_top`, `rtlsim`, `tag`, `saif` | bench source and module, RTL-sim script, PASS-line tag, SAIF DUT instance path: all five (chip) or none (sub-block: `synth`, `impl`, `srcs`, `check` only) |
| `block_tb`, `block_top`, `block_run`, `block_tag` | block bench (`blocksim`, below): its file list (sources and `-f` only, compiled with the netlist), module, run script, PASS-line tag: all four or none; independent of the chip bench |
| `root` | directory hashed whole into the provenance key (repeatable) |
| `dep` | one more file hashed into the provenance key (repeatable), e.g. a module a stimulus generator imports from outside the roots |
| `vec_export`, `vec_src`, `vec_ckpt` | sealed vectors (below): the python module of the vector export, the path patterns (relative to the tree root, bash globs; repeatable) of the python sources that define the vectors, the sha256 of the one checkpoint of the design: all or none, only with a bench |

An unknown or repeated key, a missing path or a malformed value is refused.  The provenance key adds the description's
realpath, and its files include the description, benches, scripts, every root, every dep and every file the file lists reach, so a
record of one design is refused under another and editing any of them invalidates the records.  `rtlsim` runs the
description's script with the sources and defines of `srcs.tcl` (the `run_tb_chip.sh` list check applies to `qb_chip`
only); `sim` compiles its bench with the same VCS / xsim command; PASS lines carry its tag.  The bench / script contract and
the 1-bit checks without an equivalent: `../../fp16acc/fpga/README.md`.  The verdict line ends with ` design <description>`.

Sealed vectors (a description with the `vec_*` keys; the 1-bit design and descriptions without them are unchanged):
* `run.sh vectors <out> <ckpt> [<option>...]` runs `python3 -E -s -m <vec_export> <ckpt> <out> <option>...` in the tree root (no PYTHON* variables, no user site)
  into `<out>`, refused unless `<out>` is new or empty (a dir made any other way is never sealed); the checkpoint and the
  sources must not change while it runs.  Then each dir of `<out>` (`prog/` required, `img*/`; files only) gets
  `vectors.seal`, plain text: `export <module>`, `src <digest>`, `ckpt <sha256 of the checkpoint>`, `args <the export
  arguments>`, one `file <sha256> <name>` per file.  `<digest>` = sha256 of the `sha256sum` lines of the sorted files the
  `vec_src` patterns match; any shell recomputes it in a tree root: `printf '%s\n' <patterns> | LC_ALL=C sort -u | xargs
  -d '\n' sha256sum | sha256sum`.  It ends with one `QB_FPGA_VECTORS` line per dir (fails unless the checkpoint is `vec_ckpt`).
* A dir verifies (`vec_ok`) when its seal lists exactly its other files with their sha256, `export` is `vec_export`,
  `src` is the digest of the invoking tree and `ckpt` is `vec_ckpt`.  `run.sh vecs <prog> <img>...` only verifies:
  `QB_FPGA_VECTORS <role> <seal sha256> <digest> <ckpt sha256> <dir>` per dir (role `prog`, `img0`, ... by position),
  exit status 0 only if all do (a job's pre-flight, before `synth`).
* `sim` refuses, before any build, dirs that do not verify and, with `QB_FPGA_SAIF`, a non-empty `QB_FPGA_SIMV` or
  `QB_FPGA_VCS`; it verifies again after the run (same lines required, else no SAIF), and the SAIF record has after its PASS line one line
  `vec <role> <seal sha256> <dir>` per dir.  `check` (SAIF records in `<dir>`) and `verdict` require those lines (prog + one
  per image of the PASS line) with every dir still verifying with that seal; `verdict` prints their `QB_FPGA_VECTORS` lines
  before its verdict line.

Block bench of a sub-block on its routed netlist (a datapath mis-synthesis is found at block level, not in chip-level
simulation): `run.sh blocksim <dir> [<arg>...]` (needs the block keys; refused under `qb_chip` and for a description without them).
* Needs `<dir>/route.dcp` of a PASS `impl` (as `sim`: `dcp_ok`) and writes its funcsim netlist with the `netlist` step
  (unless its record names this `route.dcp`).  The sources of `block_tb` are compiled with the netlist, `glbl` and the
  UNISIM models by the same function as `sim` (`gls_build`: `QB_FPGA_SIM` `vcs` default or `xsim`, `-timescale=1us/1ps`,
  defines of `<dir>/srcs.tcl` + `QBT_GLS`, top `block_top`) in `<dir>/blocksim/<simulator>`.  `gls_build` also writes the
  runner `bench` there: `bench <plusarg>...` runs the compiled bench, its output on stdout and appended to `sim.log`,
  followed by `QB_FPGA_BENCH_EXIT <status>`.
* Then the run script: `<block_run> <arg>...` with `QB_FPGA_BENCH` = the runner and `QB_FPGA_OUT` = `<dir>/blocksim/<simulator>/work`;
  it makes the stimulus there (on the host: it asks the compiled bench for whatever the generator needs, so nothing is
  typed by hand and no RTL build is needed) and runs the bench only through the runner; its output in `run.log`.
* PASS = the script's exit status 0, at least one simulator run and every one with exit status 0 (the runner's lines),
  and the bench's netlist-mode line `^<block_tag> GLS vectors <N> checks <M> err 0 PASS$` (M >= 1) in `sim.log` (the
  simulator's output, not the script's).  Then `<dir>/<name>_blocksim.log` (= `sim.log`) and its record
  `<name>_blocksim.log.ok`: that PASS line, key / part / period of `route.dcp.src`, `out` the log, `in` the `route.dcp`
  and the netlist; `check` verifies it (and its PASS line).  The step first deletes `<dir>/blocksim` and both files;
  `synth`, `impl` and `netlist` delete them too.  Contract of the qf_pe bench and script: `../../fp16acc/fpga/README.md`.

Tests of the shell logic (fake vivado / vcs / verilator; seeded faults must be refused, known-good cases accepted): `test_run.sh [<qc18bacc root>]`;
with `QB_TEST_PROG=<prog dir>` and `QB_TEST_IMGS="<img dir> <img dir> <img dir>"` (3 distinct images; vectors of `export_top3.py`) also the real-bench cases.
