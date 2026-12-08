# fp16acc FPGA track

The fp16acc designs run through the qc18bacc FPGA flow by import: `../../qc18bacc/fpga/run.sh` with
`QB_FPGA_DESIGN=<description>` (one of the files here); there is no second run.sh / flow.tcl and `clk.xdc` is reused as is
(every top has the ports `clk`, `rst_n`; out of context, no pins).  Steps, gates, provenance and verdict are those of
`../../qc18bacc/fpga/README.md`; a record made under one description is refused under any other (and under the 1-bit design).

| file | design |
|---|---|
| `qf_chip.design` | chip `qf_chip`: file list `../hw/rtl/qf_chip.f`, bench `../hw/tb/tb_qf_chip.sv` (`tb_qf_chip`), RTL-sim script `../hw/tb/run_tb_qf_chip.sh`, tag `QF_CHIP_TB`, SAIF instance `tb_qf_chip/dut`: all steps, verdict |
| `qf_pe.design`, `qf_col.design`, `qf_core.design` | sub-blocks routed alone (file lists `../hw/rtl/<top>.f`): `synth`, `impl` (same impl gate), `srcs`, `check`; `rtlsim` / `sim` / `power` / `verdict` are refused |

```
R=qc18bacc/fpga/run.sh; export QB_FPGA_DESIGN=fp16acc/fpga/qf_chip.design
$R synth S xcvu23p-vsva1365-2-e 7; $R impl S 7; $R rtlsim S PROG I0 I1 I2
QB_FPGA_SAIF=S/g.saif $R sim S PROG I0 I1 I2; $R power P S/route.dcp 7 S/g.saif; $R verdict S S S P
QB_FPGA_DESIGN=fp16acc/fpga/qf_pe.design $R synth PE xcvu23p-vsva1365-2-e 7 && QB_FPGA_DESIGN=fp16acc/fpga/qf_pe.design $R impl PE 7
```

Provenance: the description, every file under `../hw/rtl`, `../hw/tb` (chip only) and this directory, every file the file
list reaches (also the imported qc18bacc RTL, e.g. `qb_dec.sv`), the bench and the script are hashed, plus all of
qc18bacc `fpga/`, `hw/rtl/`, `hw/tb/`.  Run directories must lie outside these.

## Contract of the bench and the RTL-sim script (qf_chip)

File lists (`../hw/rtl/*.f`): syntax of `../../qc18bacc/fpga/qb_chip.f` (`+define+A[=v]+...`, `-f <list>`, `-x <basename>`,
`<source>`; paths relative to the list).  The defines of the list are the only defines (the description names none).

RTL-sim script `../hw/tb/run_tb_qf_chip.sh` (executable), called by `run.sh rtlsim <dir> <prog> <img>...` as
`run_tb_qf_chip.sh <prog dir> <img dir 0> ... <img dir N-1>` (N >= 1, paths as given), in the caller's directory, with:
* `QB_FPGA_SRCS` the sources in file-list order (absolute, space separated), `QB_FPGA_DEFS` the defines (`NAME` or
  `NAME=value`, space separated), `QB_FPGA_TB` the bench source, `QB_FPGA_TB_TOP` = `tb_qf_chip`,
  `QB_FPGA_OUT` = `<dir>/rtlsim` (exists; build products go below it), `QB_FPGA_TAG` = `_fpga_rtl`.
* It compiles exactly `QB_FPGA_SRCS` + `QB_FPGA_TB` with `QB_FPGA_DEFS` (no source list of its own: what it simulates is
  what synth reads), without `QBT_GLS`, top `QB_FPGA_TB_TOP`; reads no other file of the tree.
* It runs the bench with `+prog=<prog dir> +n=<N> +dir<i>=<img dir i>` (i = 0 .. N-1) `+out=$QB_FPGA_OUT +tag=$QB_FPGA_TAG`,
  sends the simulator's output to stdout (run.sh writes stdout + stderr to `<dir>/rtlsim/sim_chip_fpga_rtl.log`) and
  exits with the simulator's status (0 only on a PASS).

Bench `tb_qf_chip` (`../hw/tb/tb_qf_chip.sv`; DUT `qf_chip dut (...)`, ports by name):
* Plusargs: `+prog=` `+n=` `+dir0=` .. `+dir<N-1>=` `+out=` `+tag=`, and `+vsaif=<file>` under `QBT_VSAIF`.
  Logits of image i: `<out>/logits_img<i><tag>.txt` (run.sh deletes `rtlsim/logits_img*_fpga_rtl.txt`,
  `vcs/logits_img*_fpga_net.txt`, `xsim/...` before a run).
* It refuses (`$fatal`, before simulating) two images with equal inputs or equal expected outputs; `distinct <N>` on the PASS
  line counts pairwise-distinct images.  PASS = every output of every image equal to its expected file, no timeout.
* RTL mode (no `QBT_GLS`), last line, exactly (fields between `done` and `distinct` are free, at least one):
  `QF_CHIP_TB images <N> done <N> err 0 distinct <N> PASS`   (run.sh: `^QF_CHIP_TB images N done N .* distinct N PASS$`)
* Netlist mode (`+define+QBT_GLS`; the DUT is `qf_chip_funcsim.v` of the routed design: ports only, no hierarchical
  references into `dut`), last line:
  `QF_CHIP_TB GLS images <N> done <N> err 0 distinct <N> PASS`   (run.sh: `^QF_CHIP_TB GLS images ([0-9]+) done \1 .* distinct \1 .*PASS$`;
  the verdict reads `<N>` as field 4 and needs N >= 3 on the SAIF run)
* Compiled by run.sh with VCS `-timescale=1us/1ps`, all defines of the file list + `QBT_GLS` (+ `QBT_VSAIF`), `glbl` and the
  UNISIM models: no `timescale` of its own; first clock edge and first DUT input change after glbl's 100 ns power-on GSR.
* SAIF hook (`ifdef QBT_VSAIF`, VCS, N >= 3): at the start of the computation of image 1 `$set_toggle_region(tb_qf_chip.dut);
  $toggle_start;`, at the start of image 2 `$toggle_stop; $toggle_report(<+vsaif file>, 1.0e-12, "tb_qf_chip.dut");` and the
  window line `QF_CHIP_VSAIF <file> cycles <c0>..<c1> (<c1 - c0>)`.  The SAIF's instance nesting must be exactly
  `tb_qf_chip` / `dut`, the DUT net `clk` must toggle with the bench clock, whose period is a whole number of time units.
* Exit status 0 only after a PASS line (`$finish`); any failure ends with a FAIL line or `$fatal` (status non-zero).
* run.sh echoes the log lines that contain `QF_CHIP` (tag without `_TB`), `MISMATCH`, `Error`, `ERROR`, `Fatal`.

## Checks of the 1-bit design without an equivalent here

* The run.sh check that `run_tb_chip.sh` builds exactly the `hw/rtl` sources of `srcs.tcl` is replaced by construction:
  the script receives the source list (`QB_FPGA_SRCS`) instead of keeping its own.
* The 1-bit bench refuses vectors of another write-back latency (`prog/lat.txt`, `sched.txt` `D` line vs the DUT's `D`).
  The flow has no generic equivalent and checks nothing of the kind for qf_chip: a configuration check of its vectors
  (if the design has a parameter the vectors depend on) belongs in `tb_qf_chip` and is not enforced by run.sh.
* Tile-end cycle checks against `sched.txt` in RTL mode are a feature of the 1-bit bench; run.sh does not require them.
