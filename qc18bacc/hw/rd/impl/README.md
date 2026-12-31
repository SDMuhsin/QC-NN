# Crash-resilient implementation flow (Vivado 2024.2, xcvu23p-vsva1365-2-e)

| file | role |
|---|---|
| `launch.sh` | local: `git archive` of a commit (+ generated inputs `-g`, VERSION with md5s) -> new run dir `TAU_ROOT/<run>/` on host NN, detached runner; `-R` resumes, `-D <dcp>` = reports-only run from a routed checkpoint (`-E`: reroute run, see `reroute.sh`), `-X STEP` stop after a step, `-T` sessions per start |
| `run.sh` | build host: runs `flow.tcl` until done, retries a crashed session from the newest checkpoint (`RD_TRIES`, default 3), then `fam.py` |
| `reroute.sh` | local: reroute run `TAU_ROOT/<new run>` from `TAU_ROOT/<run>/postroute.dcp` on the same host (`launch.sh -D .. -E`): `flow.tcl` step postroute = incremental `route_design` (legalises nets with routing conflicts), the strategy's post-route `phys_opt_design` when WNS < 0, a final `route_design` if routing is still illegal; then the standard reports, power, status (`reroute_from` = WNS / unrouted / routing errors of the source dcp) |
| `flow.tcl` | steps synth, opt, place, physopt, route, postroute (each `<step>.dcp`, then `done/<step>` holding the dcp size, written only after `write_checkpoint` returned), reports, power; skips steps with a valid marker, so a truncated dcp re-runs its step |
| `lib.tcl` | run inputs, `status.txt`, metrics (WNS / WHS, unrouted, routing errors, Route 35-447 count, CLB / LUT / FF / B36 / DSP), reports, SAIF power |
| `strat/*.tcl` | directive sets: `dflt` (rd1-rd6 options; rd7), `explore` (Explore / AggressiveExplore; rd7), `spread` (AltSpreadLogic_high + AlternateCLBRouting, for high CLB fill; smoke-tested only, chipflow_test3) |
| `fam.py` | worst-path family binning of a `report_timing` file (route / logic ns, LUT levels, fanout, hard block, destination pin) |
| `saif_launch.sh`, `saif.sh` | SAIF power: ship + start the netlist simulation (local), funcsim netlist -> VCS -> window SAIF (build host); `-P` starts the power run |
| `funcsim.tcl`, `saif_scale.py` | functional netlist of a routed dcp; SAIF time-base rescale to the implementation clock + list of nets X over the whole window |
| `fetch.sh`, `status.sh`, `tau.sh` | local mirror to `LOCAL_ROOT/<run>/` (routed dcp when PASS or `-d`), one-line status, ssh helpers |
| `site.cfg` | the one place for account, host name pattern, run root, local mirror, Vivado settings, licence, askpass helper (env overrides) |

Launch (two strategies on two hosts; run names `<RUN>_<strategy>`):

    qc18bacc/hw/rd/impl/launch.sh -c <commit> -r <RUN> -H 09:dflt,10:explore -t <top> -f "<repo patterns> gen/<top>.sv" \
        -x <xdc> -F '*/u_eng/*' -g <local generated top.sv> [-S gen/<file>.saif:<scope>] [-p <period ns>]

Clock period: `chip_ooc.xdc` (full chip `rd_chip`, OOC) takes its period from the Tcl variable `::RD_PERIOD` (default 7.000; I/O budget = half a
period); `-p <ns>` sets it (run.cfg `CFG(period)`, a `clock period` line in VERSION, `period` in status.txt = the constrained clock's PERIOD).

Resume after a crash, reboot or dropped session: `qc18bacc/hw/rd/impl/launch.sh -R -r <run> -H NN`.  Reports only (e.g. new report code on an existing routed run): `launch.sh -c <commit> -r <new run> -H NN:<strategy> -D <TAU_ROOT>/<run>/postroute.dcp -F <focus>`.
Reroute (source dcp with routing errors, e.g. after the router's incremental placement): `reroute.sh -c <commit> -r <new run> -H NN:<strategy of the source run> -s <run> [-F <focus>]`.
Watch: `qc18bacc/hw/rd/impl/status.sh NN:<run> ...`.  Mirror: `qc18bacc/hw/rd/impl/fetch.sh NN <run> [-d]`.

SAIF (vector-based) power of a routed chip: `saif_launch.sh -c <commit> -r <RUN> -H NN -v <gen_chip.py vector dir> -d <host dcp>` runs `saif.sh`
(routed dcp -> functional netlist (`funcsim.tcl`) -> VCS netlist sim of `tb/tb_chip.sv` (`RD_GLS`, `RD_VSAIF`) over a steady-state window, every
image's class checked -> `saif_scale.py`: SAIF rescaled to the clock period given with `-p` + `win.saif.xnets`, every net X for more than half
the window with its X fraction, and the mean activity); after `RD_SAIF PASS` in `saif_status.txt`, `saif_launch.sh -P -r <RUN> -H NN` starts the
reports + power run `<RUN>_pwr` (`rpt/power_saif`, `rpt/power_saif_xnets`). `saif_check.tcl` checks the annotation, never the workload:
- `power_matched`: nets Vivado annotated from the SAIF.
- `power_xnets`: every X-for-more-than-half-the-window SAIF name mapped to its flat net and classed real / driven_noload / undriven / const / pin_no_net /
  absent, with the absent list in `rpt/power_saif_xabsent.txt`; real must be 0.
- `power_xbound`: Vivado's own [Power 33-288] list (message limit lifted, count checked) of annotated X nets; driven ones are forced to SP 0.5 /
  100 % toggle and re-measured.
- `power_unmatched_bound`: every driven non-constant net with no SAIF name forced to SP 0.5 / 100 % toggle and re-measured, with forced / rejected
  (macro-internal, modelled in the cell) / accepted counts.
- `power_kmatch_bound`: an ESTIMATE, not a bound, for nets our name model matches but Vivado does not (the k highest-fanout nets measured).
- `power_rst_asserted` (register-driven resets asserted more than half the window, pin polarity honoured) and `power_sync_sr` (LUT-driven set / clear).
The figure is the power of a zero-delay functional window (glitch power not included).  VCS install and licence: `site.cfg`.

Run dir: `VERSION`, `run.cfg`, `src/` (shipped tree), `gen/`, `<step>.dcp`, `done/`, `status.txt`, `runner.log`, `viv_a<N>.log`,
`rpt/` (`route_util`, `route_util_hier`, `timing_summary`, `route_status`, `paths200` + `fam_paths200.txt`, `focus200` + `fam_focus200.txt`,
`hold50`, `drc`, `congestion`, `hfn`, `hardblock`, `power_saif` or `power_vectorless`).  `hardblock_warn` (status) = used RAMB / URAM read ports without the output register + DSPs not fully registered: ADVISORY, shown in status and summaries, not part of the verdict.  `verdict PASS` = WNS >= 0, WHS >= 0, 0 unrouted,
0 routing errors, 0 Route 35-447.
