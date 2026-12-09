# fp16acc FPGA track

The fp16acc designs run through the qc18bacc FPGA flow by import: `../../qc18bacc/fpga/run.sh` with
`QB_FPGA_DESIGN=<description>` (one of the files here); there is no second run.sh / flow.tcl and `clk.xdc` is reused as is
(every top has the ports `clk`, `rst_n`; out of context, no pins).  Steps, gates, provenance and verdict are those of
`../../qc18bacc/fpga/README.md`; a record made under one description is refused under any other (and under the 1-bit design).

| file | design |
|---|---|
| `qf_chip.design` | chip `qf_chip`: file list `../hw/rtl/qf_chip.f`, bench `../hw/tb/tb_qf_chip.sv` (`tb_qf_chip`), RTL-sim script `../hw/tb/run_tb_qf_chip.sh`, tag `QF_CHIP_TB`, SAIF instance `tb_qf_chip/dut`: all steps, verdict |
| `qf_pe.design`, `qf_col.design`, `qf_core.design` | sub-blocks routed alone (file lists `../hw/rtl/<top>.f`): `synth`, `impl` (same impl gate), `srcs`, `check`; `rtlsim` / `sim` / `power` / `verdict` are refused |
| `qf_pe.design` | also `blocksim` (block bench on the routed netlist, below): bench file list `../hw/tb/tb_qf_pe.f`, module `tb_qf_pe`, run script `../hw/tb/run_tb.sh`, tag `QF_PE_TB` |
| `qf_col.design` | also `blocksim`: bench file list `../hw/tb/tb_qf_col.f`, module `tb_qf_col`, run script `../hw/tb/run_tb_col.sh`, tag `QF_COL_TB` (section "qf_col" below) |

```
R=qc18bacc/fpga/run.sh; export QB_FPGA_DESIGN=fp16acc/fpga/qf_chip.design
$R vectors V runs/fp16acc/s8kd_s0/best.pt --images 60 0 61   # V new: PROG=V/prog I0 I1 I2=V/img60 V/img0 V/img61, sealed
$R vecs PROG I0 I1 I2                                         # pre-flight on the run host (the vec_src files must be there)
$R synth S xcvu23p-vsva1365-2-e 7; $R impl S 7; $R rtlsim S PROG I0 I1 I2
QB_FPGA_SAIF=S/g.saif $R sim S PROG I0 I1 I2; $R power P S/route.dcp 7 S/g.saif; $R verdict S S S P
export QB_FPGA_DESIGN=fp16acc/fpga/qf_pe.design
$R synth PE xcvu23p-vsva1365-2-e 7 && $R impl PE 7 && $R blocksim PE [N] [seed]   # PE/qf_pe_blocksim.log(.ok)
```

Provenance: the description, every file under `../hw/rtl`, `../hw/tb` (qf_chip, qf_pe) and this directory, every file the
file lists reach (also the imported qc18bacc RTL, e.g. `qb_dec.sv`), the benches and the scripts are hashed, plus all of
qc18bacc `fpga/`, `hw/rtl/`, `hw/tb/` and the `dep` files of qf_pe / qf_col (what `gen.py` / `gen_col.py` import outside
the roots: `fp16acc/__init__.py`, `fp16acc/oracle.py`, `qc18bacc/__init__.py`, `qc18bacc/compile/__init__.py`,
`qc18bacc/compile/pe_code.py`).  Run directories must lie outside these.

Sealed vectors of qf_chip (`vec_*` keys of `qf_chip.design`, `../../qc18bacc/fpga/README.md`): `sim`, `check` and `verdict`
accept only vectors of `run.sh vectors` (export `fp16acc.compile.export`, VALIDATION images only) of the checkpoint
`vec_ckpt` (sha256 of `runs/fp16acc/s8kd_s0/best.pt`) whose seals verify against the python sources of the invoking tree:
every `*.py` of `fp16acc/`, `fp16acc/compile/`, `nn/`, `nn/model/`, `qc/`, `qc18/`, `qc18/diag/`, `qc18b/`, `qc18bacc/`,
`qc18bacc/compile/` (the directories of every repo module the export imports), so a deployed tree must hold them.  A
sign-off SAIF run takes no `QB_FPGA_SIMV` / `QB_FPGA_VCS`.

## Contract of a block bench (blocksim; qf_pe)

`run.sh blocksim <dir> [<arg>...]` (`../../qc18bacc/fpga/README.md`, "Other designs") compiles the sources of `block_tb`
(`../hw/tb/tb_qf_pe.f`: `qf_pkg.sv`, `qf_fx.sv`, `tb_qf_pe.sv`) with the routed netlist `qf_pe_funcsim.v` (module `qf_pe`,
no parameters), `+define+QBT_GLS`, a 1 us time unit, then calls the run script.
* Run script `block_run` (`../hw/tb/run_tb.sh`, executable) as `run_tb.sh <arg>...` with `QB_FPGA_BENCH` (the runner:
  `"$QB_FPGA_BENCH" <plusarg>...` runs the compiled bench) and `QB_FPGA_OUT` (its work dir).  It runs the bench only
  through the runner, makes the stimulus in `QB_FPGA_OUT` with `python3` (no numpy / torch / Verilator) from what the
  compiled bench reports, and exits non-zero on any failure.  qf_pe: `<arg>` = `[N] [seed]` (default 20000 1; a
  configuration or NPE is refused: the netlist fixes them); `"$QB_FPGA_BENCH" +cfg` prints
  `QF_PE_CFG kb <KB> mw <MW> acc_w <ACC_W> npe <NPE> lat <qf_pkg::qf_pe_lat(KB)>`, `gen.py` gets those, then
  `"$QB_FPGA_BENCH" +stim=<f> +exp=<f>` runs the vectors.  The latency comes from the package `qf_pkg` compiled into the
  bench, so stimulus and the netlist under test come from one tree (both in the provenance key).
* Bench (`tb_qf_pe`, no timescale of its own): in netlist mode the PEs are the netlist module `qf_pe` (its port widths
  must be those of the bench's KB / MW / ACC_W: `$fatal` otherwise), `qf_fx` stays RTL; first input change after
  `T0` = 10 time units (10 us, after glbl's 100 ns power-on GSR), first clock edge 5 units later.  Outputs are compared
  with `!==` (an X from the netlist fails).  Last line, exactly:
  RTL mode: `QF_PE_TB vectors <N> checks <M> err <E> PASS|FAIL`;
  netlist mode: `QF_PE_TB GLS vectors <N> checks <M> err <E> PASS|FAIL`
  (run.sh: `^QF_PE_TB GLS vectors [0-9]+ checks [1-9][0-9]* err 0 PASS$`); `$fatal` (exit status non-zero) on FAIL.
* RTL mode, locally: `fp16acc/hw/tb/run_tb.sh [N] [seed] [NPE] [KB/MW/ACC_W ...]` (Verilator; default configurations
  `9/40/52 8/44/50`: KB 9 has adder-tree groups of 3 and 1 only, KB 8 also a group of 2, and ACC_W 50 cuts its 51-bit
  tree sum).  qf_pe refuses MW < 40 at elaboration (`$fatal` in a generate branch; run_tb.sh builds with
  `-Werror-USERFATAL`).

## qf_col block bench (blocksim; same contract as qf_pe)

`tb_qf_col` (`../hw/tb/tb_qf_col.f`: `qf_pkg.sv`, `qf_fx.sv`, `tb_qf_col.sv`): 432 RTL `qf_fx` expand a binary16 window into
`win`; the DUT is one `qf_col` (netlist mode: no parameters, port widths checked with `$bits`); `+cfg` prints
`QF_COL_CFG rows <ROWS> kb <KB> mw <MW> acc_w <ACC_W> lat <qf_pkg::qf_col_lat(KB)>`; last line
`QF_COL_TB [GLS ]vectors <N> checks <M> err <E> PASS|FAIL`.  Vector files (format in `../hw/tb/gen_col.py`) start with
the configuration they were made for; the bench refuses any other.
* Sources: A = `gen_col.py` (plain Python, made on the host: directed + random streams), B = `gen_col_net.py` (torch,
  local only: real layers of the golden network on 2 VALIDATION images, expected values = the golden's accumulators,
  each asserted equal to source A's reference on the same stream).
* RTL mode: `fp16acc/hw/tb/run_tb_col.sh CKPT [N] [seed]` (Verilator build, A and B).  To pre-make the B vectors for
  netlist mode: `QF_TB_WORK=<dir> fp16acc/hw/tb/run_tb_col.sh CKPT` keeps `<dir>/vec_b` (about 17 MB), made with the
  latency of this tree's `qf_pkg`.
* Netlist mode: `run.sh blocksim <dir> [N] [seed] [VECDIR ...]` (`QB_FPGA_DESIGN=fp16acc/fpga/qf_col.design`): source A
  (default 6000 random cycles) plus one bench run per VECDIR, every run through the runner.

## Contract of the bench and the RTL-sim script (qf_chip)

File lists (`../hw/rtl/*.f`): syntax of `../../qc18bacc/fpga/qb_chip.f` (`+define+A[=v]+...`, `-f <list>`, `-x <basename>`,
`<source>`; paths relative to the list).  The defines of the list are the only defines (the description names none).

RTL-sim script `../hw/tb/run_tb_qf_chip.sh` (executable), called by `run.sh rtlsim <dir> <prog> <img>...` as
`run_tb_qf_chip.sh <prog dir> <img dir 0> ... <img dir N-1>` (N >= 3 unless `+plain`, paths as given), in the caller's
directory, with:
* `QB_FPGA_SRCS` the sources in file-list order (absolute, space separated), `QB_FPGA_DEFS` the defines (`NAME` or
  `NAME=value`, space separated), `QB_FPGA_TB` the bench source, `QB_FPGA_TB_TOP` = `tb_qf_chip`,
  `QB_FPGA_OUT` = `<dir>/rtlsim` (exists; build products go below it), `QB_FPGA_TAG` = `_fpga_rtl`.
* It compiles exactly `QB_FPGA_SRCS` + `QB_FPGA_TB` with `QB_FPGA_DEFS` (no source list of its own: what it simulates is
  what synth reads), without `QBT_GLS`, top `QB_FPGA_TB_TOP`; reads no other file of the tree.
* It runs the bench with `+prog=<prog dir> +n=<N> +dir<i>=<img dir i>` (i = 0 .. N-1) `+out=$QB_FPGA_OUT +tag=$QB_FPGA_TAG`,
  sends the simulator's output to stdout (run.sh writes stdout + stderr to `<dir>/rtlsim/sim_chip_fpga_rtl.log`) and
  exits with the simulator's status (0 only on a PASS).
* Verilator 5.050 `--binary` into `QB_FPGA_OUT/obj` (log `QB_FPGA_OUT/build.log`).  Two options through the environment
  (outside the sign-off run): `QF_CHIP_RANDINIT=<seed>` builds with `--x-initial unique` (into `obj_randinit`) and runs
  with `+verilator+rand+reset+2 +verilator+seed+<seed>`, so every register and memory without a reset starts random;
  `QF_CHIP_PLUS="<plusarg> ..."` passes more plusargs to the bench (e.g. `+abort=5000`, `+plain`).  The build fails on a
  failing elaboration-time check of a source (`-Werror-USERERROR -Werror-USERFATAL`).
  Directly, without run.sh: `QB_FPGA_SRCS="<sources of qf_chip.f>" QB_FPGA_DEFS="<its defines>" QB_FPGA_TB=fp16acc/hw/tb/tb_qf_chip.sv
  QB_FPGA_TB_TOP=tb_qf_chip QB_FPGA_OUT=<dir> QB_FPGA_TAG=_x fp16acc/hw/tb/run_tb_qf_chip.sh PROG I0 I1 I2`.

Bench `tb_qf_chip` (`../hw/tb/tb_qf_chip.sv`; DUT `qf_chip dut (...)`, ports by name):
* Plusargs: `+prog=` `+n=` (3..8; 1..8 with `+plain`; the default sequence refuses N < 3)
  `+dir0=` .. `+dir<N-1>=` `+out=` `+tag=`, and `+vsaif=<file>` under `QBT_VSAIF` (the sign-off run passes only
  these); optional `+abort=<c>` (c >= 1, default 20 000) and `+hback=<c>` (1 <= c < F0, default 2 000) move the reset
  points of X1 / X2 (below); `+plain` (diagnosis only, below).
  Logits of image i (its complete run): `<out>/logits_img<i><tag>.txt`, the format of `logits.txt` (`x` = not
  received) (run.sh deletes `rtlsim/logits_img*_fpga_rtl.txt`, `vcs/logits_img*_fpga_net.txt`, `xsim/...` before a run).
* Vectors are checked before the first clock edge (`$fatal` with a `QF_CHIP_TB REFUSED` line): `prog.txt` 30 688 lines
  with sel 0..4, `timeout.txt` one positive integer, per image `img.txt` 1 024 lines with sel 5, `logits.txt` 100
  signed decimals, in RTL mode `writes.txt` 76 800 lines (map <= 2, word <= 255, col <= 31); every line parsed, every
  address within the width of its sel.
* Sequence (default, identical in RTL and netlist mode, with or without `QBT_VSAIF`; N >= 3, because X1 / X2 use the
  data of images 1 / 2 and image 1 runs with a silent host: with N < 3 and no `+plain` the bench refuses to start, a
  `QF_CHIP_TB REFUSED` line).  A reset = rst_n low 16 edges
  (st_idle must be 0 in the last one: the chip lowers it within 8 edges of rst_n falling), release, st_idle observed 1
  within RST_RISE_MAX = 64 cycles (else FAIL); each reset prints `QF_CHIP reset <label> rise <cycles from the release>`.
  A run of image i = img.txt one write per cycle, h_go in the next cycle, collect.  Clock period 10 time units.
  1. power-on reset (`reset`); prog.txt one write per cycle (the program is never reloaded);
  2. with st_idle observed 1, a reset from idle (`ireset`);
  3. aborted attempt X1 with the data of image 1: `c` cycles after its h_go (default 20 000, `+abort=<c>`) a reset
     (`abort`; conv phase).  There no logit of X1 may have been received and, in RTL mode, 0 < core writes of X1 <
     76 800, else FAIL (`conv-phase point ... not in the conv phase`);
  4. image 0, complete; F0 = cycle of its first logit - cycle of its h_go;
  5. aborted attempt X2 with the data of image 2: F0 - HBACK cycles after its h_go (HBACK default 2 000,
     `+hback=<c>`) a reset (`habort`; head phase).  There no logit of X2 may have been received and, in RTL mode, all
     76 800 core writes of X2 must have been observed, else FAIL (`head-phase point ... not in the head phase`);
  6. images 1 .. N-1, complete, back to back.
  X1 / X2 use other image data than the run that follows them, so that state of the aborted image reused by the chip
  shows.  Their logits (and in RTL mode core writes) are checked against their image's vectors up to the reset
  (`MISMATCH img <i> X1|X2 ...`), not counted; after a release any lo_vld / cw_vld is "outside an image".  A reset point
  not reached before the attempt's 100th logit is a FAIL (`abort point ... not reached`), never a skip.
* Host contract: the host presents writes and h_go only in cycles in which the port shows st_idle = 1; after its h_go
  it presents nothing until st_idle has fallen and risen again.
* Whatever is presented in a cycle in which the port shows st_idle = 0 (during an image, during the head, during and
  after a reset until st_idle rises) is ignored by the chip, with no effect on this or any later image.  Tested by the
  hammer, part of the default sequence: in every busy period (from the first st_idle 0 observed after the bench's h_go,
  or after a reset assertion, through the release, until st_idle is observed 1) except that of the complete run of
  image 1, in every cycle in which st_idle was observed 0, the bench presents for the next edge junk: h_we and h_go
  from two LFSR bits, never both 0 (a junk write alone, a junk h_go alone, or both), with sel 0..5 in turn, an address
  within that sel's width and LFSR data new every cycle on the inputs; elsewhere only the legal
  stream, nothing between its h_go and the observed fall; an image starts on the bench's own h_go only.  From the h_go
  of the complete run of image 1 to that of image 2 the host presents exactly the legal stream: the SAIF window (the
  same two h_go) holds the nominal host activity, and one image is checked with a silent host.  Line `QF_CHIP hammer
  junk <n> cycles (write only <a>, go only <b>, both <c>); ...: <period> <a>..<b> ...` gives per hammered busy period
  (`reset ireset x1 abort img0 x2 habort img2 ..`) the first junk edge minus the observed fall (`a`) and the last
  minus the observed rise (`b`; 0 = the last cycle in which the port showed 0 was hit; `cut` = ended by a reset).
* What the default sequence (the sign-off simulation) exercises; faults of the stand-in in `test_tb_qf_chip.sh` and
  mutants of the RTL that prove each row:

  | contract clause | where in the default sequence | seeded fault that FAILs (PLAIN with `+plain`) |
  |---|---|---|
  | a reset from idle lowers st_idle | `ireset` (step 2) | `rst_hold`; RTL: rdy cleared by the first reset only |
  | st_idle back within RST_RISE_MAX of the release | all four resets | `rst_slow`, `rst_head` |
  | a reset in the conv phase keeps the program, no trace of the aborted image | X1 (step 3), then image 0 | `rst_conv`, `img_stale`; RTL: sequencer reset copy on the first reset only, host image writes dropped after an abort |
  | a reset in the head phase (before logit 0): the same | X2 (step 5), then image 1 | `rst_head`; RTL: head reset copy on the first reset only |
  | a reset from idle: the same | `ireset`, then X1 and image 0 | (as the two rows above) |
  | inputs ignored while st_idle = 0 | hammer, every busy period but image 1's | `busy_accept_go` (a junk h_go accepted), `busy_accept_we` (a junk write accepted); RTL: port gate removed (h_go and h_we gates each) |
  | the image protocol (idle, logits, core writes, timeout) | every complete run | `logit_*`, `idle_*`, `fall9`, `rise65`, `late`, `err_pulse`, `wr_*`, `lo_stray`, `noprog` |
  | one image with a silent host | the complete run of image 1 (the SAIF window) | every protocol fault above (they act on it) |

  Not sampled by the sign-off simulation: a reset inside the 100-cycle logit burst or between the 100th logit and the
  idle rise; a reset between h_go and the st_idle fall, or while the host is loading the program or an image; reset
  points of the conv and head phases other than the two sampled; the fall of st_idle within 8 edges of rst_n falling
  (checked only at the 16th edge); the outputs while rst_n is low (the monitor is
  blind during the 16 reset edges); random initial values of registers without a reset (`QF_CHIP_RANDINIT`, RTL only).
* `+plain` (diagnosis only): power-on reset, program, images 0 .. N-1 once each with a silent host (no `ireset`, X1, X2,
  hammer).  It never satisfies a gate: its last line ends in `PLAIN` (all checks held) or `FAIL`, the word PASS is
  nowhere in its output (the per-image lines say PLAIN too), and the exit status is non-zero; `+abort` / `+hback` with
  `+plain` are refused.
* Checks (each failure counted, `MISMATCH img <i>[ X1| X2] cycle <c> (+<n> after h_go) <item>`, the first 10
  printed): err = 0 in every cycle out of reset; st_idle 1 from its rise to the next h_go, falling within 8 cycles of
  h_go, 0 until the 100th logit, 1 again within 64 cycles of it; exactly 100 lo_vld with lo_idx 0..99 in order, lo_val
  `!==` logits.txt; no lo_vld outside an image or beyond the 100th (also 64 cycles after the last image); the 100th
  logit within timeout cycles
  of h_go.  RTL mode also: every `dut.u_top.cw_vld` cycle in order against writes.txt (map, word, col, data; the line
  number is printed), 76 800 per image, none outside an image.  A timeout, an idle that never returns or none after
  reset (within 64 cycles of the release) ends the run at once with the FAIL line.  `err <E>` on the last line is the
  number of failed checks (a level item, err or st_idle, counts once per run of consecutive bad cycles).
* It refuses (`$fatal`, before simulating) two images with equal inputs or equal expected outputs; `distinct <N>` on the PASS
  line counts pairwise-distinct images.  PASS = every output of every image equal to its expected file, no timeout.
* Heartbeat (both modes, always on): every 16 384 clock cycles one line `TB_HEARTBEAT cycle <c> phase <reset|prog|img<i> load|img<i> run|img<i> done>
  logits <received for the current image> err <failed checks so far>`, followed by a flush (the simulator's output goes
  through a pipe, a routed-netlist run takes hours).  It contains none of `QF_CHIP`, `MISMATCH`, `ERROR`, `Error`,
  `Fatal`, so the echo greps of run.sh and the anchored PASS gates ignore it.  Each MISMATCH line and the `QF_CHIP_VSAIF`
  line are flushed too.
* Last line: `QF_CHIP_TB [GLS ]images <N> done <D> err <E> timeout <T> logits <L> [writes <W>] cycles <C> abort <c>
  habort <h> hammer distinct <N> PASS|FAIL` (`+plain`: `... cycles <C> distinct <N> PLAIN|FAIL`); D = images whose
  complete run completed, E = failed checks (X1 / X2 included; theirs also on the line `QF_CHIP aborted attempts err
  <n>`), T = 1 after a timeout, L / W = logits / core writes (RTL mode only) of the complete runs, C = clock cycles,
  h = F0 - HBACK, the X2 reset point used (-1: not reached).  For the flow, the fields between `done` and `distinct`
  are free (at least one).
* RTL mode (no `QBT_GLS`), last line of a PASS:
  `QF_CHIP_TB images <N> done <N> err 0 ... distinct <N> PASS`   (run.sh: `^QF_CHIP_TB images N done N .* distinct N PASS$`)
* Netlist mode (`+define+QBT_GLS`; the DUT is `qf_chip_funcsim.v` of the routed design: ports only, no hierarchical
  references into `dut`), last line:
  `QF_CHIP_TB GLS images <N> done <N> err 0 ... distinct <N> PASS`
  (run.sh: `^QF_CHIP_TB GLS images ([0-9]+) done \1 .* distinct \1 .*PASS$`;
  the verdict reads `<N>` as field 4 and needs N >= 3 on the SAIF run)
* Compiled by run.sh with VCS `-timescale=1us/1ps`, all defines of the file list + `QBT_GLS` (+ `QBT_VSAIF`), `glbl` and the
  UNISIM models: no `timescale` of its own; first clock edge and first DUT input change after glbl's 100 ns power-on GSR.
* SAIF hook (`ifdef QBT_VSAIF`, VCS, N >= 3; complete runs only, never X1 / X2): at the start of the computation of
  image 1 `$set_toggle_region(tb_qf_chip.dut); $toggle_start;`, at the start of image 2 `$toggle_stop;
  $toggle_report(<+vsaif file>, 1.0e-12, "tb_qf_chip.dut");` and the window line `QF_CHIP_VSAIF <file> cycles
  <c0>..<c1> (<c1 - c0>)`.  The SAIF's instance nesting must be exactly `tb_qf_chip` / `dut`, the DUT net `clk` must
  toggle with the bench clock, whose period is a whole number of time units.
  "Start of image k" = the h_go edge of image k: the window [go 1, go 2) is one whole image period (computation of
  image 1, idle wait, load of image 2).  Start and stop are each 1 time unit after the falling clock edge before the
  h_go edge (a forked `#1`; the stimulus is untouched), never at a clk edge: DURATION = (c1 - c0) clock periods,
  holding the rising edges of cycles c0 .. c1 - 1 and the falling edge after each, so TC(`clk`) = 2 (c1 - c0) and
  2 DURATION / TC is the period (run.sh `saif_prep`).
* Exit status 0 only after a PASS line (`$finish`); any failure ends with a FAIL line or `$fatal`, a `+plain` run with
  its PLAIN line and `$fatal` (status non-zero).
* run.sh echoes the log lines that contain `QF_CHIP` (tag without `_TB`), `MISMATCH`, `Error`, `ERROR`, `Fatal`.

Self-test of the bench (outside the sign-off run; no chip RTL needed): `fp16acc/hw/tb/test_tb_qf_chip.sh VECROOT`
(VECROOT = output of `python3 -m fp16acc.compile.export`, `prog/` and three `img*/`; work dir `QF_TB_WORK` or a
removed mktemp directory).  The DUT is `../hw/tb/qf_chip_standin.sv`, a non-synthesisable `qf_chip` that replays
`writes.txt` / `logits.txt` of the image it recognises, only after receiving all of `prog.txt` in order, and seeds one
fault per run (`+qs_fault=`, list in its header).  It builds RTL mode through `run_tb_qf_chip.sh` and port-only mode
(`QBT_GLS`, the stand-in as the netlist), then checks, every case on the default sequence unless `+plain`: the good
case PASSes in both modes (lines tested with the regular expressions above; logits files equal logits.txt; the hammer
line shows every hammered busy period hit up to its last 0 cycle, X1 / X2 `cut`, the complete run of image 1 not
hammered, all three junk patterns present; the four resets back to idle within 64 cycles) and gives PLAIN with
`+plain` (exit status non-zero, no PASS in the log); the exact-limit case (`edge`: idle falls at +8, last logit at
+timeout, idle rises +64) PASSes; every fault FAILs with its item as the first MISMATCH (core-write faults FAIL in RTL
mode, PASS in port-only mode); the faults of the table above (`busy_accept_go`, `busy_accept_we`, `rst_conv`,
`rst_head`, `rst_hold`, `rst_slow`, `img_stale`) FAIL by default and give PLAIN with `+plain`, both modes (the
stand-in's head phase is 3 000 cycles, so the self-test runs the true defaults); `+abort=<c>`, `+hback=<c>` and
`QF_CHIP_RANDINIT` PASS, an abort point never reached, a head-phase point inside the core writes and `+hback` >= F0
FAIL; a source with a failing elaboration `$error` fails the script's build; equal images, two images without `+plain`
and short or malformed files are refused.  One line `ok|BAD <case>` per case, last line `failed cases: <n>` (exit
status non-zero unless 0).

## Checks of the 1-bit design without an equivalent here

* The run.sh check that `run_tb_chip.sh` builds exactly the `hw/rtl` sources of `srcs.tcl` is replaced by construction:
  the script receives the source list (`QB_FPGA_SRCS`) instead of keeping its own.
* The 1-bit bench refuses vectors of another write-back latency (`prog/lat.txt`, `sched.txt` `D` line vs the DUT's `D`).
  The flow has no generic equivalent and checks nothing of the kind for qf_chip: a configuration check of its vectors
  (if the design has a parameter the vectors depend on) belongs in `tb_qf_chip` and is not enforced by run.sh.
* Tile-end cycle checks against `sched.txt` in RTL mode are a feature of the 1-bit bench; run.sh does not require them.

## qf_core block bench (blocksim; same contract as qf_pe / qf_col)

`qf_core.design`: top `qf_core` (`../hw/rtl/qf_core.f`), bench file list `../hw/tb/tb_qf_core.f` (`qf_pkg.sv`,
`tb_qf_core.sv`), module `tb_qf_core`, run script `../hw/tb/run_tb_core.sh`, tag `QF_CORE_TB`; `dep` files those of
qf_col (what `gen_core.py` imports outside the roots).  The DUT is one `qf_core`, ports only (netlist mode: as is, port
widths checked with `$bits`); `+cfg` prints `QF_CORE_CFG lat <qf_core_lat()> col_lat <qf_col_lat(9)> lane_lat
<qf_lane_lat()>`; last line `QF_CORE_TB [GLS ]vectors <N> checks <M> err <E> PASS|FAIL`.  Vector files (format in
`../hw/tb/gen_core.py`) start with the latencies they were made for and their cycle count; the bench refuses other
latencies and a short or long file.  y_vld is compared every cycle, y / y_tag / y_sat on every expected y_vld.
* Sources: A = `gen_core.py` (plain Python, made on the host: directed + random streams; reference = `gen.Chain` over
  the column + `fp16acc.oracle.lane`), B = `gen_core_net.py` (torch, local only: segments of the command stream of
  VALIDATION image 60 on the machine of `fp16acc.compile`; expected = the machine's writes, each asserted equal to
  source A's reference on the same stream).  B has no saturation (a real image): y_sat = 1 is checked by A only.
* RTL mode: `fp16acc/hw/tb/run_tb_core.sh CKPT [N] [seed]` (Verilator build, A and B).  To pre-make the B vectors for
  netlist mode: `QF_TB_WORK=<dir> fp16acc/hw/tb/run_tb_core.sh CKPT` keeps `<dir>/vec_b` (about 35 MB, 28 154 cycles),
  made with the latencies of this tree's `qf_pkg`.
* Netlist mode: `run.sh blocksim <dir> [N] [seed] [VECDIR ...]` (`QB_FPGA_DESIGN=fp16acc/fpga/qf_core.design`): source A
  (default 6000 random cycles) plus one bench run per VECDIR, every run through the runner.
