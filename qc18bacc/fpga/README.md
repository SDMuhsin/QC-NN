# qc18bacc FPGA track

FPGA implementation of the qc18bacc 1-bit-activation QC ResNet-18 accelerator, the sibling of the ASIC track in
`../asic/` (TSMC 65 nm flow `asic/flow/`, memory-macro mapping `asic/tech/`).  Both tracks share the RTL and benches in
`../hw/` (`hw/rtl/`, `hw/tb/`): this track imports `hw/rtl` through file lists relative to this directory and never
copies or forks it; FPGA-specific files (memory mapping, constraints, build scripts) live here only.

## Files

| file | contents |
|---|---|
| `run.sh` | single entry: `run.sh synth <dir> <part> [period]`, `run.sh impl <dir> <period>`, `run.sh power <dir> <dcp> <period> [saif]`, `run.sh srcs <dir>` (Vivado batch, logs / reports in `<dir>`); `run.sh rtlsim` / `run.sh sim` (equivalence, below); `saif_prep`: a bench SAIF as read_saif reads it (DUT instance check, time base scaled from the bench clock to `<period>`, fails on `(null)`-named entries) |
| `flow.tcl` | non-project Vivado flow, out of context (no package pins): synth_design; opt (fanout replication above 512 loads) / place / phys_opt (AggressiveFanoutOpt) / route / post-route phys_opt; reports + `QB_FPGA_*` check lines; `netlist` step: functional simulation netlist of `synth.dcp`; `power` step: report_power vectorless and SAIF-annotated (`QB_FPGA_POWER` total / dynamic / static W, confidence, nets matched; `QB_FPGA_POWER_CONF` items below High with their reason) |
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

* `rtlsim` builds with `run_tb_chip.sh` (defines of `srcs.tcl`, `mem/qb_mem_fpga.sv` as extra Verilator source; it
  checks that the script's `hw/rtl` list is the one of `srcs.tcl`); PASS = logits of every image equal `logits.txt`,
  every tile end cycle-exact vs `sched.txt`; logits in `<img>/logits_rtl_fpga_rtl.txt`.
* `sim` writes the netlist (once per `synth.dcp`) and simulates bench + netlist + `glbl` on the UNISIM models of the
  Vivado install (`$XILINX_VIVADO/data/verilog/src`) in `<dir>/<simulator>`, simulator `QB_FPGA_SIM`:
  `vcs` (default; `QB_VCS_HOME`, licence from the environment, e.g. `SNPSLMD_LICENSE_FILE`): `vcs -full64 -sverilog
  -timescale=1us/1ps +define+<srcs.tcl defines>+QBT_GLS -y <unisims> +libext+.v -top tb_qb_chip -top glbl +nospecify
  +notimingcheck -j$QB_FPGA_JOBS $QB_FPGA_VCS`, then `simv`; `xsim`: `xvlog` / `xelab -L unisims_ver` (`QB_FPGA_XELAB`
  replaces the default `-mt off`).  The bench runs in its gate-level mode (`QBT_GLS`: ports only, no internal tile-end
  taps), so PASS = every logit of every image equal `logits.txt`, `err` never set, no timeout; logits in
  `<img>/logits_rtl_fpga_net.txt`, log `<dir>/<simulator>/sim.log`.  The bench (no timescale of its own) gets a 1 us
  time unit, so glbl's 100 ns power-on GSR (register INIT values) ends long before its first clock edge and host write
  (with 1 ns the GSR would swallow the first writes).
* `QB_FPGA_SAIF=<file>` (vcs, at least 3 images): SAIF of the DUT instance `tb_qb_chip.dut` (instance names of the
  netlist's `qb_chip`) over the inference window of image 1, [go of image 1, go of image 2), by the bench's
  `QBT_VSAIF` hook; the `QB_CHIP_VSAIF` line of `sim.log` gives the cycle window.  Only a PASS run leaves it, with
  `<file>.ok` (the PASS line, md5 of `synth.dcp` and of the SAIF); `run.sh power` refuses a SAIF without a matching
  `.ok` (same SAIF, `synth.dcp` next to its dcp), and a dcp other than a fully routed `route.dcp` of `impl` from that
  `synth.dcp` (`route.dcp.src`: md5 of both; `synth` deletes a stale `place.dcp` / `route.dcp`), and reads it through `saif_prep`, which fails on a `(null)` name: Vivado names an unnamed scope with declarations `(null)` in the netlist,
  so the shared RTL labels every such block (generate and procedural `begin : <label>`).

Status (2026-12-03, commit 7afc591, xcvu9p-flga2104-2-e, one from-scratch run; s0 images, val 60 first):
* `impl` at 15 ns (66.7 MHz) PASS: WNS +0.138, WHS +0.010; 0 unrouted (+ the OOC clock net), 0 routing errors, 0 DRC
  errors, 0 latches; check_timing: 0 unconstrained endpoints (168 inputs with a max-only port budget, by design).
* `sim` (VCS netlist of that `synth.dcp`) PASS on 3 / 3 images: 100 / 100 logits each, idx_err 0, extra 0; ends
  +3780 / +3748 / +3788 = `rtlsim`.
* `power` on that `route.dcp`, 15 ns: vectorless 10.659 W (dynamic 8.064, static 2.595; Medium); SAIF of image val 0
  (cycles 3780..7528) **8.363 W** (dynamic 5.806, static 2.558), confidence **High**, design nets matched 95 %
  (1101389 / 1160181): the unmatched design nets are internal nets of LUTRAM macros (58768 of 58792: SPO / DPO of
  RAMnnX1S / RAMnnX1D, one primitive in the functional netlist), annotated by Vivado propagation.
