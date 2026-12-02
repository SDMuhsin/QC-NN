# qc18bacc implementation flow

Stage-organized implementation flow of the qc18bacc chip on TSMC 65 nm: DC synthesis, IC Compiler II P&R through the
shared hard-block driver `common/block.sh`, PrimeTime, Calibre.  Blocks on the driver: the column `blocks/col`, the
act-supply block `blocks/act` and the regression block `blocks/rgr`; the hub / top blocks are to be ported onto it (see
"Removed OpenROAD-era flow").

## Layout

| dir | contents |
|---|---|
| `common/` | `env.sh` (bash: `QBF`, `ROOT`, `B`, `TOOLS`, `PY`, `QC_KL_PY`, `qb_kit`, `qb_pt`, `qb_icc2`, `qb_corners`), `block.sh` (shared ICC2 hard-block driver), `block_sdc.tcl` (netlist + P&R SDC of a hard block from its DC run), `act_chain.tcl` (the act chain contract of the act source and the column budgets, R107), `constraints.sdc` (DC / PT SDC), `limits.tcl` / `limits.txt` (sign-off limits), `derate.tcl`, `lib_cells.tcl` / `lib_tcq.py`, `kit.tcl` (kit file paths the flow derives: the ICC2 antenna rule file, R117), `eco_changes.tcl`, `queue.sh` (detached step queue per host), `status.sh` (run status digest), `deploy.sh` (immutable flow snapshot of one commit on a build host), `regress.sh` (the flow regression) |
| `synth/` | DC / top-netlist steps that produce the P&R input netlists |
| `floorplan/` | `pg_grid.tcl` (chip PG strap grid), `abstract_pins.py` / `edge_pins.py` (floorplan pin DEF / pin-only abstract) |
| `icc2/` | IC Compiler II steps (R54): `common.tcl` (kit + block config, `qb_open` / `qb_done` / `qb_qor`), `libs.tcl` (std-cell NDM, icc2_lm_shell), `init.tcl` (design library, TLU+, netlist, MCMM, SDC), `floorplan.tcl`, `place.tcl`, `cts.tcl`, `route.tcl` (`qb_route_setup` / `qb_fillers` / `qb_route_close` in common.tcl; `qb_fillers`: DCAP* then FILL* in every empty site, then R134's poly density bound `qb_po_dn`: DCAP -> FILL, most poly-dense DCAP first, until the placed masters' ALL_POLY area / die area is at or below QB_PO_DN_MAX, from the per-master poly area table `poly_area.py` makes at run time from the kit cell GDS into `rpt/<label>_poly_area.txt`, stamped with run, commit, label and the cell GDS md5; the step fails above the bound or on a missing / stale table), `eco.tcl` (R56: sources the PrimeTime change list, legalise, route_eco, refill), `outputs.tcl` (label `QB_ICC2_LABEL`), `extract.tcl` (R68: Calibre fill read back as DEF FILLS, fill-aware SPEF per sign-off corner), `abstract.tcl` (abstract LEF + port antenna data + abutment check for the top); block facts in `blocks/<b>/icc2.cfg` |
| `signoff/` | `pt/` PrimeTime (block sign-off `blk.tcl`, DMSA ECO `drv_eco.tcl`); `etm/` ETMs (`etm.tcl`, `etmcheck.py`, `etmcheck_test.py` (R137: tests of its arcs gate, synthetic ETMs and `[<etm.lib>]` a real one, mutated); `warn_allow.txt`: the extract_model warning IDs an ETM log may have, each with its reason, R127; `arc_except.txt`: the pins that need not have the setup / hold (R137: or recovery / removal) or clock -> out arcs of their direction, each with its reason, R111); `calibre/` fill, LVS source (`v2lvs_allow.txt`: the v2lvs warnings that may pass, R109), Calibre DRC / LVS (+ its ERC; `erc_allow.txt`: the ERC checks that may be NOT EXECUTED) / antenna (`drc_allow.txt`: the DRC / antenna rule checks that must be the NOT EXECUTED ones; `rulechecks.txt`: the executed rule checks of each DRC / antenna deck configuration, R127; every deck sed file states its results as `#@expect` / `#@absent` lines, cal.sh cal_deck, R109; R111: deck edits are `-f <sed file>` pairs only, an LVS add-on QB36_LVS_EXTRA has its own `#@expect` lines); `portcheck.py`; `verdict.sh` the machine verdict of a block run |
| `blocks/<b>/` | per block on the driver: `<b>.env` (parameters), `icc2.cfg` (ICC2 block config), `io_budget.tcl`, `run.sh` (steps); `blocks/act/io_budget.tcl` is also the act DC's IO budget (synth/run.sh act) |

Every block is run from a host-local copy of the repository on the build server
(`QC_BUILD` default `/tmp/$USER/qc18bacc/build`, tools in `QC_TOOLS` default `/tmp/$USER/tools`, kit paths in the
untracked `flow/tsmc65/site/*` files). P&R runs land in `$QC_BUILD/icc2/<blk>/<tag>` (`run.sh rundir <tag>`).

Unattended runs (R50): `common/queue.sh <logdir> <spec>` runs `blocks/<b>/run.sh` steps one after the other in a
detached session (setsid + nohup; kill the queue with `kill -- -<pgid>`), one spec line per step
`<wait> [VAR=val ...] <blk> <step> <run> [args]` (`<wait>`: `-` or `pid:N`, `file:PATH`, `grep:PATH:PAT`,
`need:PATH:PAT`, comma-separated); it stops at the first failure and keeps `<logdir>/queue.state` (n blk step run
status start end rc) and `q<n>_<blk>_<step>.out`.  One queue per host keeps one heavy job per host (30 GB).
`common/status.sh <run_dir|blk/tag>...` prints at most 15 lines per run: current step + elapsed, PT setup / hold / DRV
per corner, last ERROR line, last ECO round and route gate, queue.state of the run.

Exit status (R53): `synth/run.sh` (flow/tsmc65 `run_dc.sh` / `run_pt.sh`), every step of
`blocks/*/run.sh` and `signoff/calibre/*.sh` exit non-zero when a tool or a gate fails (PrimeTime: `common/env.sh qb_pt`;
ICC2: `qb_icc2`; background jobs: `qb_wait`), so a queue stops at that step.

## Column block qb_col_blk (`blocks/col`, ICC2 since R54, results/r54.md)

```
qc18bacc/asic/flow/blocks/col/run.sh pnr <tag>       # ICC2 libs init floorplan place cts route outputs + fill -> $QC_BUILD/icc2/col/<tag>
qc18bacc/asic/flow/blocks/col/run.sh fill <tag>      # (portcheck +) Calibre dummy metal of the outputs GDS -> DEF FILLS (signoff/calibre/fill_def.py) -> fill-aware ICC2 SPEFs (icc2/extract.tcl), every sign-off corner; kit dummy OD / PO (cal.sh odpo, odpo_blk.sed, R77); both fills in the chip window = DEF DIEAREA (R99)
qc18bacc/asic/flow/blocks/col/run.sh eco <tag>       # the sign-off ECO loop (common/block.sh): per round one PT DMSA ECO in every sign-off corner (signoff/pt/drv_eco.tcl: DRV, setup, hold, noise) applied by ICC2 eco.tcl, outputs + fill of its label (eco, eco2, ...)
qc18bacc/asic/flow/blocks/col/run.sh post <tag>      # PT in every sign-off corner at 6.5 ns on the ICC2 netlist + fill-aware SPEF (gzip), ETMs of every sign-off corner
qc18bacc/asic/flow/blocks/col/run.sh views <tag>     # ICC2 abstract LEF with port antenna data + antenna / abutment / PG pin gates (out/qb_col_blk.lef), etmcheck (for the chip top)
qc18bacc/asic/flow/blocks/col/run.sh calibre <tag>   # LVS source, Calibre LVS / DRC (block deck + OD.DN.1 / PO.DN.1) / antenna on the metal + OD / PO filled GDS of the fill step -> <run>/calibre
```
The label of out/ (R96, common/block.sh blk_out): `out/label.txt` names the ICC2 label whose outputs, portcheck, fill and
SPEFs out/ holds, written only once all of them passed; an unfinished label (`out/label.new`) is finished by the next fill
or eco step, and post / calibre / views / the verdict refuse a run without a complete label.  A pnr step init .. route
drops the label of out/ (R99: a partial re-run would leave out/ of the old layout under a label) and moves its ECO
history out/eco aside to out/eco.pnr_<date_time> (R106), and so does a pnr range from outputs, which first requires the
route step's log to pass (`qb_icc2 -check`, R111) and route to have completed after init .. cts (R113, "Sign-off scope"; R119: every range from floorplan .. outputs, the step before its start); the verdict checks the log of every ICC2 step of the label chain of
out/ (gate icc2_log: init .. route, each ECO round's out/eco/<label>/eco.log, outputs / extract of the label, abstract;
R111) and the legality of every ECO label after place_eco_cells and after its refill (R111); views makes the abstract
of the label of out/ only (an inherited QB_ICC2_LABEL naming another label fails; R121: one naming that label is dropped,
not recorded as a knob) and abstract.tcl records it, which the
verdict's abstract_label gate compares with out/label.txt.  The floorplan pin DEF is the run's own `<run>/pins.def`
(QB_PIN_DEF, written by the block's blk_pre_pnr before each floorplan step; R99, was one file per host).
Sign-off limits (R99): `common/limits.txt` is the one committed value of QC_UNC_SETUP / QC_UNC_HOLD / QC_IO_PCT /
QC_MAX_TRAN / QC_MAX_TRAN_PCT / QC_CLK_TRAN_MAX / QB5_SOUTH_IN, the fillers' poly density bound QB_PO_DN_MAX (R134, `icc2/common.tcl` qb_po_dn), rst_n's QB_RST_IN (R132: a clocked input of every block budget, no false path) and the act chain's QC_ACT_HOLD_HUB / QB_ACT_LAUNCH (R107) / QB_ACT_TRAN_LO / QB_ACT_TRAN_HI (R135) (both ends: `common/act_chain.tcl`) (`common/limits.tcl` qb_limit: DC / PT SDC, P&R SDC
(R103, common/block_sdc.tcl), IO budget, PT clock limit, ICC2 CTS, ICC2 setup uncertainty (R103, icc2/init.tcl qb_sdc)); an
environment value overrides it for an experiment, PrimeTime logs the values in force (QB_PT_LIMITS) and the verdict's
limits gate fails every corner where they differ from limits.txt.  DC's run.env is not read by the block PrimeTime
(R100, common/block.sh blk_pt_env: its QC_IO_PCT acted as such an override); since R107 it records the limits DC used
and every knob a DC hook declares (flow/tsmc65 `common/knobs.tcl`), and QC_IO_PCT only without a design SDC; since R115
also how the netlist was made (QC_CORNER, QC_FLIST, QC_PARAMS, QC_HOOK, QC_POST_HOOK, QC_COMPILE), and `synth/run.sh
col|rgr|act` (act: R117) set the corner of their output name (tt) and fail on an environment QC_CORNER that differs.  ECO history
(R115): a round counts (lifts a stop, gives the previous total) only by its "applied" line, written once its ICC2 eco
and the outputs / fill of its label passed (common/block.sh blk_eco_applied); R117: a history with a round of out/'s
chain without its applied line (written before R115, e.g. tau08 col/r102) is refused (blk_eco_legacy; not by the
PrimeTime-only mode), and every end of the loop before ICC2 marks the round's change list not applied.  R116: a round whose PrimeTime makes no
change for a non-zero total ends the loop before ICC2 (history line "FAIL PrimeTime made no change; unfixable:
<corner:check=n ...>", drv_eco.tcl eco_changes / eco_residual).  Noise victims PrimeTime cannot fix (fix_eco_drc never
resizes a flop; r102 [M]: a 265 um M6 run coupled to two parallel nets) are routed again with the spacing rule qb_noise
(spacing x 2; drv_eco.tcl pt_eco_ndr.txt -> icc2/common.tcl qb_eco_noise_ndr); R117: PrimeTime lists only the nets ICC2
can rule (drv_eco.tcl qb_eco_ndr_exclusion: clock-network and dont_touch nets excluded, the line eco_ndr_excluded, unfixable;
ICC2 fails on a listed net it cannot rule); such a list counts as the round's change, and a ruled net that is a victim
again ends the loop as "FAIL unfixable".
Corners (R68): one table, `flow/tsmc65/site/site.tcl` QC_SIGNOFF (kit release note RN_TCBN65GPLUS_140B NOTE I): setup
{wc wcl} x {Cworst RCworst} (ss ss_rcw wcl wcl_rcw), hold {lt ml} x {Cbest RCbest} (ff ff_rcb ml ml_rcb), tc typical (tt);
ICC2 MCMM, PT sign-off, the DMSA ECO, the block ETMs and the chip top use all of them (bash: common/env.sh `qb_corners`;
R71), DC the base corners QC_CORNERS {ss tt ff}.  Feedthroughs act -> act_o: one fixed lib
cell (blocks/col/io_budget.tcl QB5_FT), dont_touch with their act_o nets (icc2/init.tcl, PT col_blk.tcl); act[b] drive
model (R138) = the block's own act_o[b] QB5_FT through its own act_o[b] wire: -max input slew QB_ACT_TRAN_HI x its own
feedthrough input slew S, port load QB_ACT_LOAD_HI x the own act_o[b] wire capacitance, -min QB_ACT_TRAN_LO x S and no
port load, drive delay cancelled per bit / edge / min-max (port arrival = budget, gated at 1e-5 ns) (io_budget.tcl
qb5_io_drv_*; one state for timing, SI and noise in ICC2 from CTS, PT sign-off and DMSA ECO alike; R71 / R135 had
input transitions without a driving cell, a default strong driver in crosstalk analysis).  Abstract: M1 ..
M7 blocked over the die except the pins (icc2/abstract.tcl, R71; made on its own block label "abstract", R77).  Routing:
redundant vias after every detail route (R71), route setup also before CTS (R77).  Lib cells (R77, common/lib_cells.tcl):
clock-tree cells by exact family minus QC_DONT_USE, a dont_use gate in every ICC2 step / DMSA scenario / PT corner, and the
library's fastest clock -> Q (common/lib_tcq.py) as the period-independent min input delay (io_budget.tcl); IO latency
late / early per check (PT signoff/pt/io_lat.tcl, ICC2 compute_clock_latency).  Database unit = tech file 1000 / um (R77).
Port isolation (`icc2/common.tcl` qb_isolate_ports, place.tcl before place_opt; ICC2 set_isolate_ports, narrowest data
buffer, pulled to the port terminal): the input ports of a block's opt-in P(ISOLATE) (R88), and in every block each
output port whose net has an internal load (R137, qb_isolate_out_set, from the netlist: act a136's 22 registered d_*
outputs gave MEXT-75 and ETM pin caps with the internal D pin); qb_isolate_report fails an output port net with an
internal load at place, route and every ECO label.  Column and rgr have no such port: their flow is unchanged.
Inputs: netlist + SDC `$B/syn/r133_col` (`synth/run.sh col`; P&R SDC: common/block_sdc.tcl + blocks/col/io_budget.tcl
at 5.0 ns), pin positions of the reference abstract `$B/r5b_blk/qb_col_blk_ring.lef` (the ones r48 placed; its md5 in the run's
`init inputs` line, R101), written as the
floorplan DEF `<run>/pins.def` by floorplan/abstract_pins.py in the pnr step (R72). Parameters: `col.env`, `icc2.cfg`.

## Sign-off scope

The block sign-off is the machine verdict `signoff/verdict.sh` (run.sh signoff): PrimeTime timing / DRV / noise in every
sign-off corner (R119: a min pulse width / min period / recovery / removal check the design has none of is n/a with its
reason, signoff/pt/common.tcl qb_pt_na, never a checked 0; R121: n/a only without a coverage row or with Total 0, an
untested check of those types counts unless `signoff/pt/untested_except.txt` declares it with its reason, and
report_constraint's violators must be the coverage report's; R122: a coverage table row that does not parse fails, and the
DMSA ECO judges these checks with the same function, signoff/pt/common.tcl qb_pt_na_split, an undeclared untested check
being unfixable; R130: a noise load pin's slack is judged by its kind, signoff/pt/common.tcl qb_pt_noise_kind: a number
violates when negative, POSITIVE and an empty slack with total bump 0 [all aggressors screened] pass, any other value or an
empty slack with a nonzero bump makes the pin unanalysed, so act_noise_unanalysed / tie_noise_unanalysed fail; the
per-kind counts are in the noise record), the ICC2 step logs and P&R gates, Calibre LVS (+ ERC), DRC and antenna, ETMs and the abstract.  Provenance
(R113): every ICC2 step that passes appends `icc2_done <step> <label> <epoch>` to summary.txt (common/env.sh qb_icc2), and
the verdict's step_order gate requires the label chain of out/ to have completed in order (init < floorplan < place < cts
< route < ECO rounds < outputs < extract, and outputs < abstract (R114); summary.txt line order, not file times), as does a pnr range from outputs for
init .. route; each consumer step records the md5 of the files it read and wrote (`chain` lines, common/block.sh
blk_chain: fill, extract, PT and ETM per corner (R119: the ETM with its extraction log), LVS (R121: report, extraction
report, svdb/<top>.sp, ERC summary) / DRC / antenna, and (R114) the abstract: DEF of the label -> LEF,
after views checked out/ against the label's `outputs_md5` line, blk_out_check), and the verdict's md5_<step> gates hold them
against the files as they are (views: the ETMs of the label of out/).  `outputs_md5` covers the netlist, DEF and PG
netlist (R114) and the GDS (R115, common/gds_md5.py: without its time stamps; the fill step checks out/ against it
first); the verdict's lvs_source_netlist holds out/ against it.  R115: a chain line is written only when its step
passed (post: PT / ETM), calibre reads the filled GDS of the fill record (no file times), every step appends its
BLK_KNOBS line to summary.txt and the verdict's flow_snapshot gate requires one flow root (its own) for the steps it
judges (R117: and the block's committed knob values, QB_ICC2_BIN and QC_TOOLS included; which steps: below), and
(R130) its snapshot_integrity gate re-verifies that flow's snapshot as deployed, every block (column, rgr, act): its
MANIFEST.md5 (no file changed, missing or unlisted; FAIL without a manifest, i.e. a flow that is no common/deploy.sh
snapshot) and its site / kit manifest (VERSION site_md5 lines, kit_md5 lines by role: each kit file's md5 now), through
common/env.sh qb_snapshot_check, the one check regress.sh check runs too (manifest, site_now),
and the Calibre gates require Calibre's exit status 0 (R118: and no signal termination, common/env.sh qb_time_rc, as the
ICC2 / PrimeTime log checks).  Sign-off record policy (R118, PI decision): flow_snapshot judges the BLK_KNOBS lines of the
steps that produced the current artefacts only, i.e. the step instance of the latest record of each artefact of out/'s
label chain (the last `icc2_done` line of init .. route, each ECO round, outputs / extract / abstract of the label of
out/; the last `chain` line of fill, extract, abstract, LVS / DRC / antenna, PT / ETM per corner); a failed or superseded
step does not count.  Those steps must have the verdict's flow root and the committed knob values, and a recovery or
control knob on any of them (QC_PNR_FROM / QC_PNR_TO, QC_ECO_OVERRIDE_STOP, QC_ECO_PT_ONLY) fails as "<knob> on <step>:
not a sign-off record": a sign-off record is a from-scratch run with the committed settings; a run recovered with them is
for diagnosis, and its sign-off is a new run.  The fill record has the chip window calibre/die_window.sed, whose values
the verdict holds against the DIEAREA of the DEF of out/ (deck_fill / deck_odpo, R118).  The file-time fresh_* gates stay as a second check
of the links no step records; a run dir copied without its times can only fail them.
Out of scope by the project owner's decision: formal equivalence checking (LEC / Formality) of the P&R netlist against
the synthesis netlist; the CAS papers the chip is compared with do not report it.  The netlist checks the flow does make
are the port gate (signoff/portcheck.py; R122: re-run by the verdict, gate portcheck, against the DC netlist of the run's
synthesis tag), the ECO change-list gates (icc2/common.tcl qb_eco_names) and LVS against the
P&R netlist.  Also out of scope (paper-only): fabrication, IR drop / EM sign-off (no licence; a labelled PG estimate only).

## Act-supply block qb_act2_blk (`blocks/act`)

The column's chain (`run.sh pnr eco calibre post views signoff <tag>`, run dir `$QC_BUILD/icc2/act/<tag>`) on the act
DC netlist `$B/syn/r133_act` (`synth/run.sh act`; its act[b] port buffers: below), period 6.5 ns (P&R = sign-off, as the column), die 1300 x 1970 um
(`act.env`: every number with its source).  IO budget `blocks/act/io_budget.tcl`: the act DC's class table (qb7_*),
applied in P&R / PrimeTime through the column's budget procs (`::QB5_BUDGET`); act[*] is an output class there, the
source end of the act chain (`blocks/col/io_budget.tcl` qb5_act_drv / qb5_has: -max - U, -min qb_act_out_min Le,
`common/act_chain.tcl` qb_act_chain_check src).  Pins (`floorplan/edge_pins.py` opt-in abutment `<ref.lef> act <dy>`):
act[b] on the east edge facing column 0's act[b] of the column's reference abstract (COL_REFLEF), die tops aligned (y -
1140), every other port on the west edge.  PrimeTime `signoff/pt/act_blk.tcl`; opt-in verdict gate act_contract.

Column 0's act-input contract.  act[b] drives column 0's act[b], and the column's sign-off assumed (per corner, per bit):
act[b] driven by its act drive model (R138): the driver QB5_FT (BUFFD4/Z), its input slew per edge in [QB_ACT_TRAN_LO x S,
QB_ACT_TRAN_HI x S] around its own feedthrough input slew S (fixed point, qb5_io_drv_fix), the upstream act wire at most
QB_ACT_LOAD_HI x its own act_o[b] wire capacitance, act_o[b] load = its own act[b] net.  One producer: the column's post
step writes these per corner as its act-input record `out/act_in_<corner>.txt` (`signoff/pt/col_blk.tcl` head; format
and stamp run / commit / step / label / corner, and the drive bounds it was written with, which must be the limits in force:
`common/act_chain.tcl` qb_act_in_*), in its PrimeTime content chain
(`BLK_PT_OUT`, `common/block.sh` blk_post).  The act block names that column run (`act.env` ACT_COLRUN), records the
files at init (BLK_INPUTS colin_<corner>) and reads them only through `blocks/act/io_budget.tcl` qb7_col_in, which fails
unless the column's post record still holds (blk_chain_check pt for the column's label of out/) and the stamp is that
run's (run, step post, corner, label, commit of the flow its post step ran).  Consumers: ICC2 act[b] load per scenario
(`icc2.cfg` P(IO_LOAD), from CTS on as the column's act_o load) and PrimeTime act[b] load (act_blk.tcl setup); then the
sign-off judges, on the final timing state, `common/act_chain.tcl` qb_act_in_judge: `act_driver` (act[b]'s one leaf driver
not the record's cell / pin), `act_slew` (any of that driver's rise / fall x max / min input slews outside the record's
bounds of its edge) and `act_wire` (the act[b] wire capacitance above the record's bound) (R138), QB_PT_SIGNOFF counts gated by signoff/verdict.py (opt-in act_contract).
Why this mechanism and why it suffices for column 0: column 0 timed and noise-analysed its act[b] with exactly three
external facts, its driver model, the driver's input slew and wire (R138; R135: its input transition) and (on the driver's
side) its own net as load.  The act sign-off
loads act[b] with that net (the same per-bit value) and checks the other two against what column 0 applied, in the same
corner and frame (port transition into a lumped column-0 load, as column c's act_o[b] into column c+1).  Driver: the
identical lib cell / pin (not a drive-strength comparison), because column 0's noise result rests on that cell's CCS
noise model and its timing on that cell's arcs: an identical cell has identical drive and holding, a weaker or other
cell fails.  Driver input slew two-sided: a slower one delays column 0's act paths (setup, max_transition), a sharper one speeds
them up (hold): column 0 times both ends of its bounds (setup at max, hold at min), so every act[b] edge
inside them is covered (R135 / R138), and a wire at most the bound loads the driver no more than column 0 timed; arrival times are the act chain contract already (common/act_chain.tcl).  What stays as
between two columns: the act wire's resistance and coupling seen by column 0's receivers (the column pair model H27-1;
a top-level act-interface noise gate).  The act[b] drivers are QB5_FT cells in the layout (R128): the act DC inserts one
QB5_FT buffer between each act[b] port and its u_dist flop and dont_touches it and its port net (`synth/act_dc_hook.tcl`
qb7_act_port_bufs, insert_buffer before compile, checked one new cell per port); ICC2 init sizes it to QB5_FT and keeps
cell and net dont_touch (`icc2.cfg` P(FEEDTHRU) = the column's fixed-port-driver mechanism, `icc2/init.tcl`); PrimeTime
dont_touches them (act_blk.tcl setup) and act_contract judges them.

## Regression block qb_lane_n (`blocks/rgr`) and flow snapshots (`common/deploy.sh`)

Every flow change passes the regression block before it may run on the column, through its one entry point
`common/regress.sh` (local checkout; ssh command QC_SSH, as deploy.sh):
```
qc18bacc/asic/flow/common/regress.sh run <commit> <host>     # deploy.sh -> /tmp/<user>/qc18bacc/rgr_<run>, the chain detached (queue.sh)
qc18bacc/asic/flow/common/regress.sh check <host> <run> [<commit>]  # exit 0 only on: run of <commit> (default HEAD), chain complete, SIGNOFF PASS, gate set = reference
qc18bacc/asic/flow/common/regress.sh ref <host> <run> [<commit>]    # (re)writes blocks/rgr/reference.txt from a passing run of <commit>
```
`run` names the run rg<7 hex digits of the commit><first free letter> and launches pnr eco calibre post views signoff from
the snapshot (queue log dir <run dir>q); the block's configuration alone decides the run, no VAR=val on the queue line.
`check` first ties the run to the flow under test (R99): the tree in the snapshot's VERSION must have the
archived paths (`deploy.sh --paths`) of `<commit>` (or tree; default HEAD) apart from reference.txt, and (R104) the snapshot's
files must still match its MANIFEST.md5 on the host (md5sum -c, no unlisted file; common/env.sh qb_snapshot_check, R130:
shared with the verdict's snapshot_integrity gate); the reference compared with is
`<commit>`'s own blocks/rgr/reference.txt (git show), not the checkout's; then it reads the run's queue.state (exactly that chain, every step ok, rc 0),
the settings (R103): every step's `BLK_KNOBS` line (common/block.sh blk_knobs: the flow root the step ran from and
every flow knob in force, common/env.sh qb_knobs: P&R guard-bands, ECO margins / rounds / modes, pnr range, cores, ICC2
binary / label, LVS deck extras, the Calibre deck edits of every mode BLK_*_SED (R104: ant has its own, BLK_ANT_SED), the sign-off limits) must name the snapshot and equal the snapshot's committed defaults
(`run.sh knobs` in an empty environment), which equal the reference's `knobs` line, and the queue spec has no VAR=val
word; and its signoff step's verdict, which the snapshot's verdict re-run on the run dir must reproduce line for line
(R102, check verdict_rerun; R117: `run.sh verdict`, the signoff step's verdict read-only, so a check writes nothing)
(SIGNOFF PASS, no FAIL / MISSING gate, VERDICT line = the reference's) and compares its gate set (gate name x corner) with
`blocks/rgr/reference.txt`, printing the difference: a checker that adds, drops or renames a gate fails the regression
until the reference is rewritten with `ref` and the change is reviewed in the commit.  Repeatability (R109 [M],
icc2/common.tcl): ICC2 on several cores is not run-to-run repeatable, two rgr runs of one tree, knobs and inputs differ
from place_opt's global route on, also with every ICC2 repeatability option set (place_opt / refine_opt / clock_opt
`.flow.repeatability`, `route.global.deterministic`); 1-core runs are identical (two hosts) at about twice the ICC2 wall
time.  So the block runs ICC2 on 1 core (R110, PI decision: `rgr.env` QB_ICC2_CORES=1, sourced before common/env.sh's
default 16; an environment value fails the knobs check), and `check` also compares the route label's netlist / DEF md5
(summary.txt `outputs_md5 route`, common/block.sh blk_out_md5: without the writers' comment lines) with the reference's
`route_md5` line, which `ref` writes from a 1-core run, and (R121) every ECO label's with its `eco_md5` lines; and (R122)
the executed rule checks of the DRC and antenna runs (a deck edit that drops rule checks fails), R127: against the count
`signoff/calibre/rulechecks.txt` commits for the run's deck edits (common/block.sh blk_rulechecks, also the verdict's
`rulechecks` gate; before, the reference's `rulechecks` line).  common/queue.sh does not source env.sh (R110): a step's
environment is the queue's plus its VAR=val words.  By hand, the chain is:
```
qc18bacc/asic/flow/common/deploy.sh <commit> <host>:<dir>    # git archive of qc18bacc/asic/flow + flow/tsmc65 at <commit> + the host's untracked site files -> <dir>
qc18bacc/asic/flow/synth/run.sh rgr                          # once per build root: DC of one PPU lane -> $B/syn/r133_rgr
<dir>/qc18bacc/asic/flow/blocks/rgr/run.sh pnr <tag>         # the column's pnr (libs .. outputs, portcheck, fill) -> $B/icc2/rgr/<tag>
<dir>/qc18bacc/asic/flow/blocks/rgr/run.sh <eco|calibre|post|views|signoff> <tag>   # the rest of the chain, in this order
```
deploy.sh archives a commit (or tree) id, never the working tree: every tracked file of qc18bacc/asic/flow, flow/tsmc65
and the qc18bacc/hw/rtl files the synth DC file lists read (`deploy.sh --paths`); from the host only the untracked kit-derived site files of flow/tsmc65/site (R100: before, the
host's whole flow/ including tracked lib.tcl / tool.sh).  It writes VERSION (commit, tree, site source, the site manifest
= one `site_md5 <md5> <path>` line per site file, deploy time) and MANIFEST.md5 (every other file), verifies both on the
host, makes the snapshot read-only and refuses an existing <dir>.  The site manifest also has (R115) one `kit_md5 <role>
<md5>` line per kit file the flow reads by path, keyed by role (common/env.sh qb_kit_files, the one role table: tech file,
cell LEF / GDS, TLU+ per corner and map, timing .db and liberty per corner, Calibre decks, LVS cell spice, R117 the ICC2
antenna rule file: common/kit.tcl, site.tcl QC_MW; the paths are
resolved on the host only, so neither VERSION nor the reference names a kit file), and `check` re-checks every manifest
line on the host (site_now).  `check` also compares the site manifest and the run's
inputs from outside the snapshot (summary.txt `init inputs`: md5 of netlist, DC SDC, run.env, then the block's own
`BLK_INPUTS`, e.g. the column's reference abstract (R101), the regression block's DC database (R109); written by common/block.sh blk_inputs after each successful init step (R109; init.tcl refuses an existing design library); every later reader, the portcheck and the floorplan pin
DEF, gets the file through blk_input, which fails unless its md5 is still the recorded one, R102)
with the reference (R100): a new site file or a re-synthesised netlist needs a reviewed `ref`.  The block uses the shared driver like the column: `rgr.env` (netlist tag, period 2.5 ns, die 130 x 130 um, pins,
the column's P&R guard-bands QC_PNR_GUARD_HOLD 0.010 ns / QC_PNR_GUARD_TRAN 0.05, as `col.env`, ICC2 cores 1; environment overrides them),
`icc2.cfg` (the column's opt-ins HOLD_RESERVE / ISOLATE / VIRTUAL_FILL / PREROUTE_CAP_SCALE / PREROUTE_SETUP_MARGIN and, R109, its per-bit chain IO IO_LOAD / IO_DRV (R138 drive model), y_o -> x, on this design), `io_budget.tcl` (the column's budget procs with
its own class table `::QB5_BUDGET`), pins: `floorplan/edge_pins.py` (pin-only abstract LEF: inputs west, outputs east on
M3 tracks) -> `floorplan/abstract_pins.py` (floorplan DEF).  Block-config hooks of the shared ICC2 steps: `P(IO_SAMPLE)`
(init's logged IO delays) and `P(IO_PAIR)` (qb_io_lat's port-to-port clock delays; the column: act[0] -> act_o[0]).
Every step of the driver runs on it (step 2): `eco`, `calibre`, `post`, `views`, `signoff` as the column's.  PrimeTime:
`signoff/pt/blk.tcl` is the one block sign-off (setup, report, gates, noise); a block's BLK_PT sets its IO budget and
hooks (`qb_blk_hook`: design setup, path classes, extra lines / reports / noise gates) and sources it:
`signoff/pt/col_blk.tcl` (the act feedthrough: QB5_FT dont_touch, act_o load, act drive model R138 (timing = noise state),
act_noise gate, the act-input record), `signoff/pt/act_blk.tcl` (column 0's act[b] load, act_contract counts),
`signoff/pt/rgr_blk.tcl` (input -> reg, reg -> output; x[*] on the chain drive model, R138).
Block-only gates are opt-in: icc2/abstract.tcl abutment with `P(ABUT_PAIR)` (blocks/col/icc2.cfg), signoff/verdict.sh
`-g` from the block's `BLK_GATES` (the column: act_noise, abstract_abutment; the act block: act_contract; checked also
whenever a run has their evidence).

## Inputs: netlists, top netlist (`synth/`)

```
qc18bacc/asic/flow/synth/run.sh col [r133_col]   # column DC -> syn/r133_col (a DC step refuses an existing syn/<tag>, R133)
qc18bacc/asic/flow/synth/run.sh rgr [r133_rgr]   # regression block DC -> syn/r133_rgr
qc18bacc/asic/flow/synth/run.sh act [r133_act]   # act DC (S1T, R128 act[b] port buffers) -> syn/r133_act
qc18bacc/asic/flow/synth/run.sh chip <tag>       # chip DC -> syn/r26_ptr (hub partition source), syn/r35_ptr (top)
qc18bacc/asic/flow/synth/run.sh topnl r35_w      # top netlist -> $B/r35/top_r35.v (+ bpins / equiv / actmap) from the frozen partition $B/r35_w
qc18bacc/asic/flow/synth/run.sh actpins          # $B/r35/col_act_pins.txt (act pins aligned to the column abstract)
qc18bacc/asic/flow/synth/run.sh macros           # ARM SRAM views
```
These steps were moved path-only from their rounds in R47 (not re-run then). Not
recorded at the time and reconstructed from logs: the act DC (`$B/r35_actsyn.out`), the r35_ptr chip DC (`$B/r35_syn.out`),
`col_act_pins.txt`. Frozen artifacts with no producer in this flow: `$B/r5d_Ctiles` (PE tiles of the R5d column run) and
`$B/r5b_blk` (reference column abstract + ETMs of R5b; `git show c9ea93f:qc18bacc/impl/r5b/run.sh` blk step), the hub
`r37_ssx*_ports.txt` port lists (R37, partly hand-edited), the hub partitions `$B/r26_w` / `$B/r35_w` (removed `part` step).

## Removed OpenROAD-era flow

The OpenROAD P&R flow of the act / hub / top blocks (`blocks/{act,hub,top}` but `blocks/act/io_budget.tcl`,
`floorplan/` pins / PDN / macro placement, `place/`, `cts/`, `route/`, `repair/`, `common/or.sh` / `qb.tcl` /
`lib_pincap.py`, `signoff/spef.sh` / `antenna.tcl` / `drc_hist.py` / `hub_check_ant.tcl`, the OpenROAD-only PT / ETM /
Calibre scripts, the one-corner DRV ECO mode of `signoff/pt/drv_eco.tcl`, the hub partition step `synth/run.sh part` =
`synth/partition.sh` + `part_*`, which read the netlist with OpenROAD), the R47 equivalence proof and the old
`impl/` -> `flow/` file map were removed (OpenROAD is not run again; P&R is ICC2).  The last commit that has them is
1ea4f5e: `git show 1ea4f5e:qc18bacc/asic/flow/<path>`, e.g. `blocks/hub/run.sh` or this README.  The hub / top blocks
are to be ported anew onto `common/block.sh`, as `blocks/col`, `blocks/act` and `blocks/rgr` are; the hub partitioning is to be
re-implemented with ICC2 / DC / PrimeTime netlist reading in the chip-level port.
