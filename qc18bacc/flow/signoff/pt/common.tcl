# PrimeTime helpers shared by the sign-off / ETM scripts (signoff/pt/blk.tcl + its blocks col_blk.tcl / rgr_blk.tcl,
# signoff/etm/etm.tcl).  Sourcing it also sets the sign-off timer options (the callers read the SPEF and update_timing
# after it):
#   timing_crpr_threshold_ps 1 (PT default 5): exact clock reconvergence pessimism removal.  The CCS receiver model gives
#   the clock leaf nets different early / late loads (r55 ff: 0.214 / 0.348 pF behind cts_inv_32429549), so a flop pair on
#   one leaf net has ~5 ps of common-path pessimism; at the default threshold PT credited 0.4 ps of it (last common pin
#   placed 3 levels up), ICC2 (exact CRPR) 5.7 ps: the R54 / R55 ff hold misses on direct flop-to-flop paths (R55 [M]).
#   1 ps is PT's floor (R59 [M]: set to 0 / 0.1 it reads back 1), so a leaf-net split below ~1 ps still gets ~0 credit
#   (R59: t1_reg_10_ -> t2_reg_10_ PT 0.06 ps vs ICC2 1.6 ps); the analysis is already on_chip_variation (report_design).
#   si_enable_analysis true (R62): crosstalk delta delay / noise-aware timing on the coupled ICC2 SPEF (flow/icc2 qb_timer
#   time.si_enable_analysis).  The app variable alone does not keep the coupling: read_parasitics grounds every coupling
#   capacitance unless it is given -keep_capacitive_coupling (R63 [M]: "Reduced coupling capacitances : 2029860",
#   XTALK-011 "SI enabled but no SI data"), so every PrimeTime script reads its SPEF through qb_pt_spef.  common/env.sh
#   qb_pt gates it: a PT run fails on XTALK-011 or a non-zero reduced-coupling count.
#   qb_pt_spef <spef>         read_parasitics of the ICC2 SPEF with its coupling capacitances kept (SI); the side
#                             process's log goes to $QB_PT_PARA_LOG (common/env.sh qb_pt: <log>_parasitics.log, one per
#                             run, so two PT runs in one dir never share parasitics_command.log; R74 lost a log that way)
#   qb_pt_spef_file <dir> <top> <corner>  the block SPEF of a corner: <dir>/out/<top>_<corner>_pt.spef.gz (ICC2
#                             flow/icc2/extract.tcl, R71) or _pt.spef (OpenROAD def2spef flows); error if none or both
#   qb_pt_lat <dir> <corner>  insertion delay L of this corner: p50 of the late rise arrival at the IO-path register clock
#                             pins (signoff/pt/io_lat.tcl qb_clk_arrival late; ICC2's io pair regs, R85); "<p50> <min> <max>" written to
#                             <dir>/out/clk_lat_<corner>.txt (the block's clock latency for the chip top), by a
#                             sign-off session only: a setup-only session (::QB_PT_SETUP_ONLY: the DMSA ECO scenarios,
#                             diagnostics) leaves the file alone.  The QB_PT_LAT log line carries the three values as written
#                             and says whether they were; signoff/verdict.py gate clk_lat: the file = the post step's line
#   qb_pt_ann                 SPEF annotation line "total N rc_network N coupled_network N not_annotated N" (totals row
#                             of report_annotated_parasitics; with coupling kept it has the Coupled network column, R64)
#                             + the not-annotated split (driverless / loadless / pin_to_pin rows).  Annotation gate (R71):
#                             QB_PT_SIGNOFF unannotated_pin_to_pin N = the Not Annotated count of the "Pin to pin nets"
#                             rows (internal + boundary: nets with a driver and at least one load), -1 if the rows are
#                             missing; common/env.sh qb_pt fails on non-zero.  R68 [M] r68 ss: the 6090 not annotated =
#                             5913 driverless (DC's undriven hierarchical nets) + 177 loadless (SYNOPSYS_UNCONNECTED_*
#                             outputs), 0 pin-to-pin
#   qb_pt_paths <rpt> <a> ..  path report <rpt>: one report_timing per argument list <a>, each with -slack_lesser_than
#                             QB_PT_ANY_SLACK (R71: PrimeTime lists only violators when -max_paths / -nworst > 1 and no
#                             slack bound is given, so the R68 reports of clean runs were empty; with the bound the
#                             worst N paths are always on disk as sign-off evidence)
#   qb_pt_clk_tran            the ONE clock-network transition limit (R92, PI decision; QC_CLK_TRAN_MAX of
#                             common/limits.txt, common/limits.tcl qb_limit, R99): set_max_transition -clock_path on every clock, applied when sourced, so the
#                             sign-off scripts and the DMSA ECO setup (drv_eco.tcl sources the block script) check and
#                             fix the clock network against it (before: the 0.5 ns design limit only; CTS builds to 0.15)
#   qb_pt_drv <fh>            sign-off DRV line: max-transition violators split into data pins and clock-network pins
#                             (get_clock_network_objects + the clock sources; the latter against QC_CLK_TRAN_MAX, with
#                             the worst clock-network transition) and max-capacitance violators, each report_constraint's
#                             and the pins over their limit by the pin attributes (qb_pt_drv_viol; max_capacitance R122,
#                             max_transition R123; ports R124); returns "max_transition
#                             N max_capacitance N clock_max_transition N" (a QB_PT_SIGNOFF gate line, blk.tcl)
#   qb_pt_slack_viol <check>  setup / hold / recovery / removal violators: report_constraint's and every endpoint of a
#                             path with slack < 0 (R124, see the proc; blk.tcl's setup / hold gates, qb_pt_async_count)
#   qb_pt_async <fh>          recovery / removal violators (checks of asynchronous set / clear pins; qb_pt_slack_viol,
#                             report_constraint -recovery / -removal): constraint types of their own, outside the -max_delay /
#                             -min_delay reports the setup / hold counts read.  The clock-gating checks are inside those
#                             ([M] r91b ss / ff, every check made to fail: the 227 clock_gating_setup / _hold endpoints
#                             of the ICG E pins, group **clock_gating_default**, are 227 of the 31527 -max_delay / -min_delay
#                             violators).  r91b has no async set / clear pin (all_registers -async_pins 0), so these counts
#                             guard a future one.  "async ..." line to fh; returns "recovery N removal N" (QB_PT_SIGNOFF;
#                             n/a for a type the design has no check of, qb_pt_na)
#   qb_pt_async_count         the counts alone: "recovery N removal N" (qb_pt_async; the ECO's state through qb_pt_na_split,
#                             drv_eco.tcl)
#   qb_pt_na <counts> <fh>    the sign-off counts "<key> N ..." with each check of ::QB_PT_NA_KEYS (min_pulse_width,
#                             min_period, recovery, removal) that PrimeTime times nowhere as n/a, not 0 (R119; round-19
#                             finding [M] rgr: "This design has no constraints of the specified types" for -min_period,
#                             and a "min_period 0" that checked nothing; rgr has no async pin, rst_n is synchronous and a
#                             false path, so recovery / removal had none either).  Not applicable = report_analysis_coverage
#                             has no row of that type or its Total is 0 (R121; round-20 finding: a Total > 0 with no check
#                             met or violated, i.e. all untested, was n/a too), and report_constraint lists no violator;
#                             untested checks count unless signoff/pt/untested_except.txt declares them, and
#                             the violators (slack < 0, R124) must be the coverage's (R121; qb_pt_na_judge; the ECO judges
#                             them the same, qb_pt_na_split, R122).  The reason is
#                             one "QB_PT_NA <key> <reason>" log line; a "<key> <value>: <why>" line to fh.  common/env.sh qb_pt
#                             passes n/a only for a key with such a line (and reason), signoff/verdict.py prints the reason
#                             as the gate's evidence.  [M] rgr rg822a612a ss: min_pulse_width 518 checks met, min_period /
#                             recovery / removal no row; col r91b ss: min_pulse_width 52264 met, the others no row
#   qb_pt_check_count <check> violations of one check_timing check: 0 on "check_timing succeeded", else the sum of its
#                             "There are N" counts, -1 if it reports neither (a gate never passes on an unread report)
#   qb_pt_coverage <fh>       coverage gates (R92): what the checks above do NOT time must be explained by the design.
#                             "coverage ..." lines to fh and QB_PT_SIGNOFF counts (common/env.sh qb_pt fails on non-zero):
#                             unconstrained_endpoints (check_timing), unclocked_inputs (qb_pt_unclocked_inputs: input
#                             ports without a clock-relative input delay but the declared untimed ones, R109),
#                             unclocked_register_pins (register clock pins no
#                             clock reaches), loops (check_timing + loop-breaking disabled arcs), unexpected_disabled_arcs
#                             (every disabled arc of report_disable_timing must be flag p / C on a cell with an input
#                             pin on a tie-cell net, and every constant pin a tie output or such an input: r91b [M] 146
#                             TIEL + 1 TIEH -> 227 clock-gate TE pins + 1 EDFQD2 E = the 228 "invalid end points" of
#                             UITE-416; 910 arcs = 4 per gate + 2), floating_nets (a load and no driver; with
#                             qb_pt_ann's pin-to-pin gate every net with a load is driven and annotated: r91b [M] the
#                             829 driverless nets have no load, bus bits the flattened netlist leaves dangling)
#   qb_pt_si_checks <fh> <rpt> [<noise state>]  sign-off checks beyond delta delay (R67): the clock pulse checks
#                             (qb_pt_pulse_viol, R124; n/a: qb_pt_na), then crosstalk noise /
#                             glitch (update_noise on the coupled SPEF against the CCS-noise immunity of the libraries;
#                             report_noise -all_violators, every listed pin counts, above_low and below_high) ->
#                             <rpt>_pulse.rpt, <rpt>_noise.rpt, a "signoff ..." line to fh and QB_PT_SIGNOFF on stdout,
#                             which common/env.sh qb_pt gates (a non-zero count fails the PT run).
#                             <noise state> (R92): the block's command that puts the session into its noise-only
#                             analysis state (the column: blocks/col/io_budget.tcl qb5_act_noise_driver), run after
#                             the pulse checks and before update_noise; its record is the "noise_state ..." line, and
#                             noise_undriven_ports (check_timing no_driving_cell in that state: port-driven nets
#                             PrimeTime would hold with no driver model) joins the QB_PT_SIGNOFF counts.  The caller
#                             must have written every timing result before: the session is in the noise state afterwards
#   qb_pt_neg <slack string>  1 when a slack PrimeTime gives as text is negative by its sign ("-0.000000" too, R126)
#   qb_pt_names <collection>  get_object_name, {} for an empty collection (no SEL-003 warning, R127)
#   qb_pt_noise_viol <report> the violators of a report_noise -all_violators -nosplit report (every listed pin line counts;
#                             qb_pt_si_checks, the ECO's noise counts signoff/pt/drv_eco.tcl)
#   qb_pt_noise_pins <region pins ...>  after update_noise: {violators text unanalysed} of load pins, each in the noise
#                             region(s) (above_low / below_high) it is listed under, from their si_noise_* pin attributes
#                             (pins PrimeTime gave a bump, worst total bump, negative slacks; unanalysed: pins on a net
#                             with an aggressor and no bump in a region of theirs, or with an unexpected slack, see the proc)
#   qb_pt_noise_kind <slack> <bump>  the kind of a pin's noise slack: number, POSITIVE, screened, unexpected (R130)
#   qb_pt_noise_detail <region pins ...>  qb_pt_noise_pins after a detailed noise analysis of every net (the act pins of
#                             the column, signoff/pt/col_blk.tcl; the tie-net pins, qb_pt_tie_noise); the session stays in it
#   qb_pt_tie_noise <region pins ...>  {"tie_noise N tie_noise_unanalysed N" text}: qb_pt_noise_detail of the constant
#                             drivers' load pins (qb_pt_const_hold), gated by the sign-off (qb_pt_si_checks) and the ECO
#   qb_pt_const_hold <corner> holding model of the constant drivers (R92): the kit's tie cells have no noise model
#                             (check_noise "none": r91b 147 driver pins, holding 227 clock-gate TE pins and one flop E),
#                             so a "noise 0" said nothing about those pins.  The kit does give the tie's resistance to
#                             its rail (liberty intrinsic_parasitic / intrinsic_resistance, signoff/pt/lib_hold_res.py
#                             on the corner's library: tc TIEL 1.285, TIEH 2.423 kohm); it becomes the lib pin's
#                             steady-state resistance (set_steady_state_resistance, above and below its rail) for every
#                             such cell the design uses.  Returns {record {above_low <tie-low load pins> below_high
#                             <tie-high load pins>}}; qb_pt_si_checks writes the "noise_hold ..." line and gates
#                             noise_undriven_pins = check_noise's "none" count after it, and tie_noise / _unanalysed
#   qb_etm_context            ETM extraction context (R45 bug 2): no driving cell on any input, clk included
#                             (constraints.sdc / the hub SDC put a BUFFD4 on the data inputs and a CKBD8 on clk,
#                             extract_model then varied the driving cell's *input* slew: MEXT-81, and the R63 clock
#                             tables ignored the clk slew), so the ETM index is the port slew.  extract_model writes an
#                             input pin's max_transition = the context slew of its port (R64 [M] on r62: input transition
#                             0 -> 0 on every input, 0.2 -> 0.2; a port set_max_transition or the extract_model_*_
#                             transition_limit variables leave it at 0), so every input gets the design max_transition
#                             (constraints.sdc qb_max_tran) as its input transition, and the tables are
#                             characterised up to that limit (extract_model_{data,clock}_transition_limit, default 5 ns).
#                             Output load index (R71): extract_model_capacitance_limit = the largest library
#                             max_capacitance of the cells driving the output ports (unset it is 64 pF, MEXT-6; R71 [M]
#                             r68 ss: 17 driver lib pins, 0.033 .. 0.790 pF).  The ETM tables start at 0 ns slew (R71 [M]
#                             index_1 0, 0.0311 .. 0.5), below the library's 0.0046 ns: the RC-011 extrapolation
#                             warnings of an ETM log are those zero-slew index points on the first cells behind the
#                             ports (r68 ss: slews 0.0001 .. 0.0004 ns)
#   qb_etm_ref <file>         the netlist reference of the session's ETM, read by signoff/etm/etmcheck.py (R98):
#                             first line "QB_ETM_REF period <P> max_transition <mt>" (the one clock's period, the
#                             design max_transition of qb_etm_context), then "<port> <in|out|inout> <cap pF>" per port:
#                             the port net's total_capacitance_max for an input (= the ETM input pin capacitance), its
#                             wire_capacitance_max for an output (= the ETM output pin capacitance; R98 [M] r97x wcl:
#                             all 12354 ports equal to the Liberty's 6 decimals)
#   OCV derate late 1.05 / early 0.95 on cell + net delays (common/derate.tcl, the same as the ICC2 timer), applied when
#   sourced (after the caller's constraints)
set ::QB_PT_DIR [file normalize [file dirname [info script]]]
source [file normalize [file dirname [info script]]/../../common/limits.tcl]
set_app_var timing_crpr_threshold_ps 1
set_app_var si_enable_analysis true
# DRV on case-constant nets too (R100; [M] hunt on a06c97, col s96b ss: report_constraint max_capacitance 4 vs 5 pins over
# their limit by the pin attributes): PrimeTime leaves tie / constant nets out of the max_capacitance / max_transition
# checks unless these are true.  Every PrimeTime session of the flow (sign-off, DMSA ECO scenarios, ETMs) sources this file.
set_app_var timing_enable_max_capacitance_set_case_analysis true
set_app_var timing_enable_max_transition_set_case_analysis true
source [file normalize [file dirname [info script]]/../../common/derate.tcl]
qb_derate
source [file normalize [file dirname [info script]]/io_lat.tcl]
# qb_pt_neg <slack string>: 1 when a slack PrimeTime gives as text (a pin attribute, a report field) is negative: a
# number whose sign is "-", also "-0.000000".  Why not "$s < 0" (R126 [M] rgr ml_rcb, one pin's noise margin stepped
# around its bump): si_noise_slack_* is a 6-decimal string, so a violator of slack -3e-7 .. -5e-8 V read "-0.000000" =
# -0.0, not < 0, while report_noise -all_violators listed it; +5e-8 read "0.000000" and was not listed.  The sign is the
# violation.  Users: qb_pt_noise_pins (noise slack attributes), qb_pt_pulse_viol (report_min_pulse_width / min_period rows)
proc qb_pt_neg {s} { return [expr {[string is double -strict $s] && [string index [string trim $s] 0] eq "-"}] }
# qb_pt_names <collection>: the object names of a collection, {} for an empty one.  get_object_name of an empty
# collection warns "Nothing implicitly matched ''" (SEL-003): R127, round-25 finding [M] rgr rg375e945a, 6 per sign-off
# session and in the DMSA ECO scenarios from qb_pt_slack_viol's all_registers -async_pins on a design without an async
# pin (R109 guarded qb_pt_coverage the same way).  Every get_object_name of a collection that can be empty goes through it.
proc qb_pt_names {c} { if {[sizeof_collection $c]} { return [get_object_name $c] }; return {} }
proc qb_pt_lat {dir corner} {
    lassign [qb_clk_arrival late] L n mn mx p10 p90
    # a setup-only session (ECO scenario, diagnostic) must not replace the value a sign-off session recorded for the chip top
    set w [expr {![info exists ::QB_PT_SETUP_ONLY]}]
    if {$w} { file mkdir $dir/out; set f [open $dir/out/clk_lat_$corner.txt w]; puts $f "$L $mn $mx"; close $f }
    puts [format "QB_PT_LAT %s L %s min %s max %s (p50 / min / max of %d IO-path register clock pins; p10 %.3f p90 %.3f) %s" \
        $corner $L $mn $mx $n $p10 $p90 [expr {$w ? "written to out/clk_lat_$corner.txt" : "not written (setup-only session)"}]]
    return $L
}
# qb_pt_ann_rows <report_annotated_parasitics text>: {pin_to_pin N driverless N loadless N} = the Not Annotated counts of
# those rows (internal + boundary), -1 where the row pair is missing (qb_pt_ann; the ECO's pre-fix record, drv_eco.tcl)
proc qb_pt_ann_rows {ann} {
    set out {}
    foreach k {pin_to_pin driverless loadless} r {{Pin to pin} Driverless Loadless} {
        set n 0; set m 0
        foreach {- v} [regexp -all -line -inline "^\\s*- $r nets\\s*\\|(?:\\s*\\d+\\s*\\|){5}\\s*(\\d+)\\s*\\|" $ann] { incr n $v; incr m }
        lappend out $k [expr {$m == 2 ? $n : -1}]
    }
    return $out
}
proc qb_pt_ann {} {
    redirect -variable ann { report_annotated_parasitics }
    array set n [qb_pt_ann_rows $ann]
    puts "QB_PT_SIGNOFF unannotated_pin_to_pin $n(pin_to_pin)"
    if {![regexp {\n\s*\|\s*(\d+)\s*\|\s*\d+\s*\|\s*\d+\s*\|\s*(\d+)\s*\|\s*(\d+)\s*\|\s*(\d+)\s*\|} $ann -> tot rc cc na]} { return NA }
    return "total $tot rc_network $rc coupled_network $cc not_annotated $na (driverless $n(driverless) loadless $n(loadless) pin_to_pin $n(pin_to_pin))"
}
set ::QB_PT_ANY_SLACK 1e9
proc qb_pt_paths {rpt args} {
    redirect $rpt { foreach a $args { report_timing -slack_lesser_than $::QB_PT_ANY_SLACK -nosplit {*}$a } }
}
proc qb_pt_clk_tran {} {
    set_max_transition [qb_limit QC_CLK_TRAN_MAX] -clock_path [all_clocks]
    puts "QB_PT_CLK_TRAN clock-network max_transition [qb_limit QC_CLK_TRAN_MAX] ns on [sizeof_collection [all_clocks]] clocks (QC_CLK_TRAN_MAX)"
}
qb_pt_clk_tran
# The counts below read reports captured with redirect.  An error of such a report command is NOT lost: its message goes
# to the variable, not the log, but PrimeTime's "Diagnostics summary: N errors" at exit counts it and common/env.sh
# qb_pt fails the session on it (diagnostics_errors).  [M] R100: 9 errors in that line against 4 visible '^Error' log
# lines, = get_message_info -error_count; [M] R104 tau14: two seeded failing reports under redirect, 0 '^Error' log
# lines, "Diagnostics summary: 2 errors", evidence bad.
proc qb_pt_drv {fh} {
    lassign [qb_pt_drv_viol max_transition] t tr ta
    set cp [get_clock_network_objects -type pin -include_clock_gating_network]
    foreach p [concat [get_object_name $cp] [get_object_name [get_attribute [all_clocks] sources]]] { set ck($p) 1 }
    set nd 0; set nc 0
    foreach p $t { if {[info exists ck($p)]} { incr nc } else { incr nd } }
    set w 0.0
    foreach a {actual_rise_transition_max actual_fall_transition_max} {
        foreach x [get_attribute -quiet $cp $a] { if {[string is double -strict $x] && $x > $w} { set w $x } }
    }
    lassign [qb_pt_drv_viol max_capacitance] mc mr ma
    puts $fh [format "drv max_transition_violators %d (data + clock: report_constraint %d, over by the pin attributes %d; design max_transition %s) max_capacitance_violators %d (report_constraint %d, over by the pin attributes %d) clock_max_transition_violators %d (clock network %d pins, worst %.4f ns, limit QC_CLK_TRAN_MAX %s)" \
        $nd $tr $ta [get_attribute [current_design] max_transition] [llength $mc] $mr $ma $nc [sizeof_collection $cp] $w [qb_limit QC_CLK_TRAN_MAX]]
    return "max_transition $nd max_capacitance [llength $mc] clock_max_transition $nc"
}
# qb_pt_viol_pins <report_constraint -all_violators -nosplit text>: the pin / port names of its VIOLATED rows ([ \t], not \s:
# \s also matches the newline, and the header's dash line then swallowed the first violator line)
proc qb_pt_viol_pins {rpt} { return [lmap {- p} [regexp -all -line -inline {^[ \t]*(\S+)[ \t].*VIOLATED} $rpt] { set p }] }
# The pin attributes report_constraint evaluates for a DRV type (man pin_attributes): the value and its constraining limit
array set ::QB_PT_DRV_ATTR {
    max_transition  {drc_actual_max_transition constraining_max_transition}
    max_capacitance {drc_actual_max_capacitance drc_constraining_max_capacitance}
}
# qb_pt_drv_scan <max_transition|max_capacitance> [<margin>]: {name value limit over} of every pin and port whose value is
# at or above limit x (1 - margin) by those attributes (ports have them too, R124), over = value > limit (the ECO's guard
# band, signoff/pt/drv_eco.tcl qb_eco_guard; margin 0: the pins / ports at or over their limit)
proc qb_pt_drv_scan {ty {m 0}} {
    lassign $::QB_PT_DRV_ATTR($ty) a l
    set f "defined($a) && defined($l)"
    set out {}
    foreach P [list [get_pins -quiet -hierarchical -filter $f] [get_ports -quiet * -filter $f]] {
        set i -1
        foreach x [get_attribute -quiet $P $a] y [get_attribute -quiet $P $l] {
            incr i
            if {$x >= $y * (1 - $m)} { lappend out [list [get_object_name [index_collection $P $i]] $x $y [expr {$x > $y}]] }
        }
    }
    return $out
}
# qb_pt_pp <names>: {pins ports} of leaf pin names (with a /) and port names (without), two collections (qb_pt_drv_scan's
# names back as objects: the ECO's guard, drv_eco.tcl)
proc qb_pt_pp {names} {
    set p {}; set q {}
    foreach n $names { if {[string first / $n] >= 0} { lappend p $n } else { lappend q $n } }
    return [list [get_pins -quiet $p] [get_ports -quiet $q]]
}
# qb_pt_drv_viol <max_transition|max_capacitance>: {violators n_report n_attributes}: the pins / ports over their limit =
# report_constraint's violators and every pin whose value exceeds its constraining limit by the pin attributes (strict >),
# sorted unique; the sign-off max_transition / clock_max_transition / max_capacitance gates (qb_pt_drv) and the ECO's counts
# (drv_eco.tcl qb_eco_timing_count).  Why
# both (R122; round-21 finding [M] tau08 col/r103 round 1, ff_rcb, reproduced on a copy at the route label: report_constraint
# 1 violator, the attribute scan 2): the second pin, u_core/g_fq_0__g_fc_0__g_fi_7__u_lf/g_fin2_u_fa/U15/Z (AN2XD1), has
# 0.065864377 pF against the library max_capacitance 0.065850 of its lib pin (no design, net or pin limit; not a port), the
# same attributes report_constraint prints for the first pin, and report_constraint does not list it even at 6 digits:
# its verdict has a tolerance, [M] that pin under a stepped pin-level limit is listed at an excess of 2.4e-5 pF and not at
# 1.9e-5 (-0.000014 at the library limit).  max_transition has the same tolerance (R123 [M] d103 ff_rcb / ss / wcl, a
# pin-level limit stepped under the nearest data pin and clock-network pin, limits 0.16 .. 0.50 ns: not listed at an
# excess of 1.9e-5 ns, listed at 2.1e-5, at -significant_digits 6 and the default alike: an absolute ~2e-5 library
# units), for the clock-path limit (constraining_max_transition = QC_CLK_TRAN_MAX there) too; that data had no pin in
# the gap (report_constraint 0 / 10 / 5 = the scan's).  Ports the same (R124 [M] rgr rg6f907f1a ff_rcb, a port-level
# limit stepped under the port's value: output vld_o max_transition, input rst_n max_transition / max_capacitance not
# listed at an excess of 1.5e-5, listed at 2.5e-5; output ports have no max_capacitance check): the scan reads ports too.
proc qb_pt_drv_viol {ty} {
    redirect -variable r { report_constraint -$ty -all_violators -nosplit }
    set v [qb_pt_viol_pins $r]; set a {}
    foreach e [qb_pt_drv_scan $ty] { if {[lindex $e 3]} { lappend a [lindex $e 0] } }
    return [list [lsort -unique [concat $v $a]] [llength $v] [llength $a]]
}
# qb_pt_slack_viol <setup|hold|recovery|removal>: {violators n_report tns}: the endpoints of that check with a negative
# slack, sorted (the endpoints of every timed path of slack < 0, get_timing_paths: one path per endpoint and path group, all
# groups; a register async pin's paths are its recovery / removal checks, all_registers -async_pins, every other endpoint's
# setup / hold); n_report = report_constraint's violators of the type (-max_delay / -min_delay / -recovery / -removal),
# each of which must be such an endpoint (error otherwise); tns = the sum of each violator's worst slack (ns).  The
# sign-off setup / hold (blk.tcl) and recovery / removal (qb_pt_async_count) gates and the ECO's counts (drv_eco.tcl
# qb_eco_timing_count).  Why not report_constraint alone (R124 [M] rgr rg6f907f1a ff_rcb, one path seeded by a clock
# uncertainty step; recovery / removal on a flop with an async clear added in the session): it does not list a
# violator of slack -1.9e-5 ns or above, it lists -2.1e-5 (setup, hold, recovery, removal alike; report_timing labels it
# "MET: ignoring floating-point imprecision"), the same ~2e-5 absolute tolerance as the DRV checks (qb_pt_drv_viol); col
# d103 ff_rcb / ss setup the same at 4x the path delay.  [M] equal counts at real violations: setup 22 / 130, hold 164 /
# 223 endpoints both ways.
proc qb_pt_slack_viol {ck} {
    lassign [dict get {setup {max_delay max 0} hold {min_delay min 0} recovery {recovery max 1} removal {removal min 1}} $ck] t dt as
    redirect -variable r { report_constraint -$t -all_violators -nosplit }
    set v [qb_pt_viol_pins $r]
    foreach p [qb_pt_names [all_registers -async_pins]] { set A($p) 1 }
    set cap 1000000
    set P [get_timing_paths -delay_type $dt -max_paths $cap -slack_lesser_than 0]
    if {[sizeof_collection $P] >= $cap} { error "qb_pt_slack_viol $ck: $cap paths of slack < 0 or more (a path group may be cut)" }
    set w [dict create]
    foreach_in_collection p $P {
        set e [get_object_name [get_attribute $p endpoint]]
        if {[info exists A($e)] != $as} continue
        set s [get_attribute $p slack]
        if {![dict exists $w $e] || $s < [dict get $w $e]} { dict set w $e $s }
    }
    set miss [lmap e $v { if {[dict exists $w $e]} continue; set e }]
    if {[llength $miss]} { error "qb_pt_slack_viol $ck: [llength $miss] report_constraint violators without a path of slack < 0 ([lrange $miss 0 4])" }
    set tns 0.0; dict for {e s} $w { set tns [expr {$tns + $s}] }
    return [list [lsort [dict keys $w]] [llength $v] $tns]
}
proc qb_pt_async_count {} {
    return "recovery [llength [lindex [qb_pt_slack_viol recovery] 0]] removal [llength [lindex [qb_pt_slack_viol removal] 0]]"
}
proc qb_pt_async {fh} {
    set l [qb_pt_na [qb_pt_async_count] $fh]
    puts $fh "async $l (register async set / clear pins [sizeof_collection [all_registers -async_pins]])"
    return $l
}
proc qb_pt_check_count {check} {
    redirect -variable t { check_timing -override_defaults $check }
    if {[regexp {check_timing succeeded} $t]} { return 0 }
    set n 0; foreach {- v} [regexp -all -inline {There (?:are|is) (\d+)} $t] { incr n $v }
    return [expr {$n ? $n : -1}]
}
# qb_pt_unclocked_inputs: {N text}, N = the input ports without a clock-relative input delay on every edge (min / max x
# rise / fall: report_port -input_delay, a "--" field or no related clock) but the clock sources and the deliberate
# untimed inputs ::QB_UNTIMED_INPUTS (common/constraints.sdc: rst_n, a false path), + every declared name that is no
# input port; -1 when the report does not list every input port once (unparsed).  R109; hunt round 12: the coverage
# counted unconstrained endpoints only, so an input the IO budget missed started no timed path.  check_timing
# no_input_delay is no such check: [M] tau14 PrimeTime on rgr rgf51c41ba ss, remove_input_delay x[0] -> "check_timing
# succeeded" while report_port listed x[0] "--" and get_timing_paths -from x[0] found no path.
proc qb_pt_unclocked_inputs {} {
    set ins [get_ports -quiet * -filter "direction==in || direction==inout"]
    if {![sizeof_collection $ins]} { return [list 0 "no input port"] }
    redirect -variable t { report_port -input_delay -nosplit $ins }
    set seen {}; set nd {}
    # (rows "<port> <min rise> <min fall> <max rise> <max fall> <clock> <pin>" after the dash line; [ \t], not \s: \s
    # also matches the newline)
    foreach {- p f} [regexp -all -inline -line {^(\S+)((?:[ \t]+\S+){6})[ \t]*$} [regsub {^.*?\n-{20,}\n} $t {}]] {
        lappend seen $p
        lassign $f a b c d ck
        if {"--" in [list $a $b $c $d $ck]} { lappend nd $p }
    }
    set want [lsort [get_object_name $ins]]
    if {[lsort $seen] ne $want} { return [list -1 "unparsed: report_port -input_delay listed [llength $seen] of [llength $want] input ports"] }
    set ck [qb_pt_names [get_attribute -quiet [get_clocks -quiet *] sources]]
    set dl [expr {[info exists ::QB_UNTIMED_INPUTS] ? $::QB_UNTIMED_INPUTS : {}}]
    set u [lmap w $nd { if {$w in $ck || $w in $dl} continue; set w }]
    lappend u {*}[lmap w $dl { if {$w in $want} continue; string cat "declared_not_an_input:" $w }]
    return [list [llength $u] "without input delay [llength $nd] ([lrange $nd 0 4]), clock sources ($ck), declared untimed ($dl), unexplained ([lrange $u 0 4])"]
}
proc qb_pt_coverage {{fh ""}} {
    set leaf [get_pins -quiet -hierarchical * -filter "is_hierarchical==false"]
    # constants: tie cells (constant output, no input pin) and the input pins on their nets; anything else is a stray.
    # (R109; hunt round 12: on a design without constants, e.g. rgr, the collection commands below got empty collections
    # and PrimeTime warned SEL-003 twice per session: each step only on a non-empty collection)
    set cv [filter_collection $leaf "defined(case_value)"]
    set src {}; set tied {}; set stray {}
    if {[sizeof_collection $cv]} {
        foreach_in_collection p [filter_collection $cv "direction==out"] {
            if {![sizeof_collection [get_pins -quiet -of_objects [get_cells -of_objects $p] -filter "direction==in"]]} { append_to_collection src $p }
        }
        if {[sizeof_collection $src]} { set tied [get_pins -quiet -leaf -of_objects [get_nets -quiet -segments -of_objects $src] -filter "direction==in"] }
        set ex [expr {[sizeof_collection $src] ? [add_to_collection $src $tied] : {}}]
        set stray [expr {[sizeof_collection $ex] ? [remove_from_collection $cv $ex] : $cv}]
    }
    if {[sizeof_collection $tied]} { foreach c [get_object_name [get_cells -quiet -of_objects $tied]] { set tc($c) 1 } }
    # disabled arcs: expected = flag p / C (propagated constant, conditional arc) on a cell with a tie-driven input
    redirect -variable dis { report_disable_timing -nosplit }
    array set nf {p 0 C 0}; set bad 0; set loopf 0; set body 0
    foreach l [split $dis "\n"] {
        if {[string match "---*" $l]} { set body 1; continue }
        if {!$body || [string trim $l] eq "" || [string trim $l] eq "1"} continue
        if {![regexp {^(\S+)\s+\S+\s+\S+\s+\S+\s+([cCdflLmpuU])(?:\s|$)} $l -> cell f]} { incr bad; continue }
        if {$f eq "l" || $f eq "L"} { incr loopf; continue }
        if {($f eq "p" || $f eq "C") && [info exists tc($cell)]} { incr nf($f) } else { incr bad }
    }
    # nets with a load (leaf input pin, output port) and no driver (leaf output pin, input port): floating inputs
    foreach {v pd qd} {D "direction==out || direction==inout" "direction==in || direction==inout" L "direction==in" "direction==out"} {
        set $v [add_to_collection -unique [get_nets -quiet -top_net_of_hierarchical_group -segments -of_objects [filter_collection $leaf $pd]] \
            [get_nets -quiet -top_net_of_hierarchical_group -segments -of_objects [get_ports -quiet * -filter $qd]]]
    }
    set fl [remove_from_collection $L $D]
    set regc [all_registers -clock_pins]
    set r(unconstrained_endpoints) [qb_pt_check_count unconstrained_endpoints]
    lassign [qb_pt_unclocked_inputs] r(unclocked_inputs) ui
    set r(unclocked_register_pins) [expr {[sizeof_collection $regc] ? [sizeof_collection [filter_collection $regc "undefined(clocks)"]] : 0}]
    set r(loops) [expr {[set n [qb_pt_check_count loops]] < 0 ? -1 : $n + $loopf}]
    set r(unexpected_disabled_arcs) [expr {$bad + [sizeof_collection $stray]}]
    set r(floating_nets) [sizeof_collection $fl]
    set l {}; foreach k {unconstrained_endpoints unclocked_inputs unclocked_register_pins loops unexpected_disabled_arcs floating_nets} { lappend l $k $r($k) }
    if {$fh ne ""} {
        puts $fh "coverage inputs $ui"
        puts $fh "coverage register_clock_pins [sizeof_collection $regc] constants: tie_cells [sizeof_collection $src] tied_input_pins [sizeof_collection $tied] on [array size tc] cells, stray_constant_pins [sizeof_collection $stray]; disabled_arcs p $nf(p) C $nf(C) on those cells, other $bad loop_breaking $loopf; nets with_driver [sizeof_collection $D] with_load [sizeof_collection $L] floating [sizeof_collection $fl] [expr {[sizeof_collection $fl] ? [lrange [get_object_name $fl] 0 2] : ""}]"
        puts $fh "coverage_gate $l"
        puts "QB_PT_SIGNOFF $l"
    }
    return $l
}
proc qb_pt_spef {spef} {
    if {[info exists ::env(QB_PT_PARA_LOG)]} { set_app_var parasitics_log_file $::env(QB_PT_PARA_LOG) }
    read_parasitics -keep_capacitive_coupling -format spef $spef
}
proc qb_pt_spef_file {dir top corner} {
    set f [glob -nocomplain $dir/out/${top}_${corner}_pt.spef $dir/out/${top}_${corner}_pt.spef.gz]
    if {[llength $f] != 1} { error "qb_pt_spef_file: [llength $f] SPEFs of $top $corner in $dir/out ($f)" }
    return [lindex $f 0]
}
proc qb_etm_context {} {
    set in [all_inputs]
    set mt [get_attribute [current_design] max_transition]
    remove_driving_cell $in
    set_input_transition $mt $in
    set_app_var extract_model_data_transition_limit $mt
    set_app_var extract_model_clock_transition_limit $mt
    puts "QB_ETM inputs: driving cells removed, input transition = table limit = max_transition $mt on [sizeof_collection $in] ports"
    set drv [get_pins -quiet -leaf -of_objects [get_nets -of_objects [all_outputs]] -filter "direction==out"]
    set mc {}
    foreach_in_collection lp [get_lib_pins -quiet -of_objects $drv] {
        set v [get_attribute -quiet $lp max_capacitance]; if {[string is double -strict $v]} { lappend mc $v }
    }
    if {![llength $mc]} { error "qb_etm_context: no library max_capacitance on the [sizeof_collection $drv] output drivers" }
    set_app_var extract_model_capacitance_limit [tcl::mathfunc::max {*}$mc]
    puts "QB_ETM outputs: capacitance limit = max library max_capacitance of [llength $mc] driver lib pins ([sizeof_collection $drv] pins) = [tcl::mathfunc::max {*}$mc] pF"
}
proc qb_etm_ref {file} {
    set ck [all_clocks]
    if {[sizeof_collection $ck] != 1} { error "qb_etm_ref: [sizeof_collection $ck] clocks, the ETM check needs exactly one period" }
    set f [open $file w]
    puts $f [format "QB_ETM_REF period %.6f max_transition %.6f" [get_attribute $ck period] [get_attribute [current_design] max_transition]]
    foreach_in_collection q [get_ports *] {
        set d [get_attribute $q direction]
        set c [get_attribute [get_nets -of_objects $q] [expr {$d eq "out" ? "wire_capacitance_max" : "total_capacitance_max"}]]
        puts $f [format "%s %s %.6f" [get_object_name $q] $d $c]
    }
    close $f
}
set ::QB_PT_NA_KEYS {min_pulse_width min_period recovery removal}
# qb_pt_untested_except [<file>]: the declared exceptions of untested checks, signoff/pt/untested_except.txt (R121), a list
# {<check type> <pin regexp> <PrimeTime untested reason> <why>} ...; an error on a line not of that form
proc qb_pt_untested_except {{file ""}} {
    if {$file eq ""} { set file $::QB_PT_DIR/untested_except.txt }
    set f [open $file]; set t [read $f]; close $f
    set out {}
    foreach l [split $t "\n"] {
        if {[regexp {^\s*(#|$)} $l]} continue
        if {![regexp {^(\S+)\s+(\S+)\s+(\S+)\s+--\s+(\S.*)$} $l -> k p r w] || $k ni $::QB_PT_NA_KEYS} {
            error "qb_pt_untested_except: $file line not '<[join $::QB_PT_NA_KEYS |]> <pin regexp> <untested reason> -- <why>': $l"
        }
        lappend out [list $k $p $r $w]
    }
    return $out
}
# qb_pt_na_judge <key> <count> <violators> <note> <coverage text> <exceptions>: {value why untested} of one
# check type of ::QB_PT_NA_KEYS (qb_pt_na_eval; pure, on report texts, so seeded reports test it).  <violators> =
# qb_pt_na_viol's "<section>:<pin>[(<edge>)]" (the checks of slack < 0, R124: report_constraint's own rows omit those
# above -2e-5 ns, which the coverage counts violated: [M] rgr rg6f907f1a ff_rcb, min pulse width / recovery / removal
# seeded at -1e-5 -> coverage violated 1, report_constraint 0), <note> its remark.  <coverage text> =
# report_analysis_coverage -status_details {untested violated} -check_type <keys>: the summary table (header "Type of
# Check Total Met Violated Untested", a dash line, one row "<type> <total> <met> (<%>) <violated> (<%>) <untested> (<%>)"
# per type, a dash line, the row "All Checks" of the same form), then the checks "<pin> [<related pin>] [<clock>] <type>
# untested <reason>" / "... <type> <slack>".  untested = the undeclared untested checks counted in value (0 otherwise).
# value:
#   -1     the coverage report does not parse (R122; round-21 finding: a row of the type that failed to parse read as "no
#          <type> check", i.e. n/a: every row of the summary table must parse, and the All Checks totals must be the sum of
#          the rows), its untested / violated rows of the type are not its Untested / Violated
#          count, or (R121; round-20 hardening) the violators disagree with the coverage's violated checks (a coverage
#          check's (rise) / (fall) aside: the recovery / removal endpoint is the pin, R124 [M] above):
#          a violator outside the clock_tree_pulse_width section that is no violated check, or a violated check that is no
#          violator ([M] a min pulse width seeded on qb_clk: rgr rg822a612a ss 2 ns, report_constraint 259
#          sequential_clock_pulse_width + 13 clock_tree_pulse_width rows (clock buffers, the clk port), the coverage 259
#          violated; col r91b ss 4 ns, 25905 + 1121 rows, the coverage 26132 = 25905 + the 227 clock-gate CP pins of the
#          clock-tree section)
#   n/a    the coverage has no row of the type or its Total is 0, and report_constraint has no violator
#   else   <count> + the untested checks of the type no declared exception covers (R121; round-20 finding: a row with Total
#          > 0 and every check untested was n/a, so nothing was checked); an exception (<exceptions>,
#          qb_pt_untested_except) covers a check of its type whose whole pin name its regexp matches, of the same
#          PrimeTime untested reason
proc qb_pt_na_judge {k v viol note cov exc} {
    # the summary table, line by line: the rows between the dash line under the header and the next dash line, then All
    # Checks (the check list after it has a dash line of its own)
    set L [split $cov "\n"]; set dash {^-{20,}[ \t]*$}
    set i [lsearch -regexp $L {^Type of Check[ \t]+Total[ \t]+Met[ \t]+Violated[ \t]+Untested[ \t]*$}]
    if {$i < 0 || ![regexp $dash [lindex $L [incr i]]]} { return [list -1 "unparsed report_analysis_coverage: no summary table" 0] }
    set row {^(\S+(?: Checks)?)[ \t]+(\d+)[ \t]+(\d+)[ \t]*\([^)]*\)[ \t]+(\d+)[ \t]*\([^)]*\)[ \t]+(\d+)[ \t]*\([^)]*\)[ \t]*$}
    set sum {0 0 0 0}; set r {}
    while {[incr i] < [llength $L] && ![regexp $dash [lindex $L $i]]} {
        set l [lindex $L $i]
        if {![regexp $row $l -> ty a b c d] || $ty eq "All Checks"} { return [list -1 "unparsed report_analysis_coverage row '$l'" 0] }
        dict set r $ty [list $a $b $c $d]; set sum [lmap s $sum x [list $a $b $c $d] { expr {$s + $x} }]
    }
    set all [lindex $L [incr i]]
    if {![regexp $row $all -> ty a b c d] || $ty ne "All Checks" || [list $a $b $c $d] ne $sum} {
        return [list -1 "unparsed report_analysis_coverage: All Checks row '$all' is not the sum of the rows ($sum)" 0]
    }
    if {[dict exists $r $k]} {
        lassign [dict get $r $k] tot met vio un
        set what "report_analysis_coverage: $k total $tot met $met violated $vio untested $un"
    } else {
        lassign {0 0 0 0} tot met vio un; set what "report_analysis_coverage: no $k check"
    }
    # the violators by section: S = outside clock_tree_pulse_width, T = in it, each as "<pin>[(<edge>)]"
    set S {}; set T {}
    foreach c $viol {
        if {![regexp {^([a-z_]*):(.+)$} $c -> sec pin]} { return [list -1 "$what; -$k: unparsed violator '$c'" 0] }
        if {$sec eq "clock_tree_pulse_width"} { lappend T $pin } else { lappend S $pin }
    }
    # the coverage's violated checks "<pin>[(<edge>)] [<related pin>] [<clock>] <type> <slack>" (a (rise) / (fall) edge off)
    set V [lmap {- p} [regexp -all -inline -line "^(\\S+)\[ \t\]+(?:.*\[ \t\])?$k\[ \t\]+-?\[0-9.\]+\[ \t\]*$" $cov] { regsub {\((?:rise|fall)\)$} $p {} }]
    if {[llength $V] != $vio} { return [list -1 "$what; [llength $V] violated $k rows listed" 0] }
    # every violator outside the clock-tree section is a violated coverage check, and every violated check a violator of
    # either section ([M] col r91b ss, 4 ns seeded: the 227 clock-gate CP pins are coverage checks listed under
    # clock_tree_pulse_width)
    set rcw "[llength $S] violators + [llength $T] clock_tree_pulse_width[expr {$note ne "" ? " ($note)" : ""}]"
    foreach x {V S T} { array set in$x {}; foreach p [set $x] { set in${x}($p) 1 } }
    set miss [concat [lmap p $S { if {[info exists inV($p)]} continue; set p }] [lmap p $V { if {[info exists inS($p)] || [info exists inT($p)]} continue; set p }]]
    if {[llength $miss]} { return [list -1 "$what; report_constraint -$k: $rcw: [llength $miss] violators not the coverage's ([lrange $miss 0 4])" 0] }
    if {$tot == 0} { return [list [expr {$v == 0 ? "n/a" : $v}] "$what; report_constraint -$k: $rcw" 0] }
    set rows [regexp -all -inline -line "^(\\S+)\[ \t\]+(?:.*\[ \t\])?$k\[ \t\]+untested\[ \t\]+(\\S+)\[ \t\]*$" $cov]
    if {[llength $rows] / 3 != $un} { return [list -1 "$what; [expr {[llength $rows] / 3}] untested $k rows listed" 0] }
    set bad {}; set ok 0
    foreach {- pin why} $rows {
        set hit 0
        foreach e $exc { lassign $e ek ep er; if {$ek eq $k && $er eq $why && [regexp "^(?:$ep)\$" $pin]} { set hit 1; break } }
        if {$hit} { incr ok } else { lappend bad "$pin:$why" }
    }
    return [list [expr {$v + [llength $bad]}] "$what (untested: declared exceptions $ok, undeclared [llength $bad][expr {[llength $bad] ? " [lrange $bad 0 4]" : ""}]); report_constraint -$k: $rcw" [llength $bad]]
}
# qb_pt_na_eval <counts>: {<key> {value why untested} ...} = qb_pt_na_judge of each key of ::QB_PT_NA_KEYS in the counts
# "<key> N ..." on this session's reports (the one judgement of these checks: the sign-off's qb_pt_na and the ECO's
# qb_pt_na_split)
proc qb_pt_na_eval {counts} {
    redirect -variable cov { report_analysis_coverage -status_details {untested violated} -check_type $::QB_PT_NA_KEYS -nosplit }
    set exc [qb_pt_untested_except]
    set out {}
    foreach {k v} $counts {
        if {$k ni $::QB_PT_NA_KEYS} continue
        dict set out $k [qb_pt_na_judge $k $v {*}[qb_pt_na_viol $k] $cov $exc]
    }
    return $out
}
# qb_pt_na_viol <key of ::QB_PT_NA_KEYS>: {violators note} for qb_pt_na_judge: the checks of slack < 0 as
# "<section>:<pin>[(<edge>)]" (qb_pt_pulse_viol; recovery / removal: qb_pt_slack_viol's endpoints, section ""), note =
# report_constraint's "no constraints of the specified types" when it says so, its violator count otherwise
proc qb_pt_na_viol {k} {
    if {$k in {recovery removal}} {
        lassign [qb_pt_slack_viol $k] v n
        return [list [lmap e $v { set e ":$e" }] "report_constraint $n"]
    }
    lassign [qb_pt_pulse_viol $k] v r
    return [list $v [expr {[regexp {no constraints of the specified types} $r] ? "no constraints of the specified types" : "report_constraint [regexp -all -line {VIOLATED} $r]"}]]
}
# qb_pt_na <counts> <fh>: the sign-off counts with each key of ::QB_PT_NA_KEYS judged (qb_pt_na_eval: its value replaces
# the count; one "<key> <value>: <why>" line to fh); n/a also gives the log line "QB_PT_NA <key> <why>", which common/env.sh
# qb_pt and signoff/verdict.py require (why "report_analysis_coverage: no <key> check; ..." or "...: <key> total 0 ...")
proc qb_pt_na {counts fh} {
    set j [qb_pt_na_eval $counts]
    set out {}
    foreach {k v} $counts {
        if {[dict exists $j $k]} {
            lassign [dict get $j $k] v why
            puts $fh "$k $v: $why"
            if {$v eq "n/a"} { puts "QB_PT_NA $k $why" }
        }
        lappend out $k $v
    }
    return $out
}
# qb_pt_na_split <counts>: the same judgement (qb_pt_na_eval) in the ECO's form (signoff/pt/drv_eco.tcl qb_eco_timing_count /
# qb_eco_signoff_count, R122; round-21 finding: the ECO counted report_constraint's violators only, so an undeclared
# untested check failed the sign-off and passed the ECO's convergence): each key <k> of ::QB_PT_NA_KEYS becomes
# "<k> <violators> <k>_untested <n>", n = the undeclared untested checks (unfixable: no ECO pass makes a check tested), -1
# when the reports do not parse (qb_pt_na_judge -1); n/a = "<k> 0 <k>_untested 0".  Other keys pass unchanged.
proc qb_pt_na_split {counts} {
    set j [qb_pt_na_eval $counts]
    set out {}
    foreach {k v} $counts {
        if {![dict exists $j $k]} { lappend out $k $v; continue }
        lassign [dict get $j $k] x - u
        lappend out {*}[expr {$x eq "n/a" ? [list $k 0 ${k}_untested 0] : $x < 0 ? [list $k 0 ${k}_untested -1] : [list $k [expr {$x - $u}] ${k}_untested $u]}]
    }
    return $out
}
# qb_pt_pulse_viol <min_pulse_width|min_period>: {violators report_constraint_text}: the checks "<section>:<pin>[(<edge>)]"
# of slack < 0 in the full check report (report_min_pulse_width / report_min_period, every check, 10 digits), sorted
# unique; every VIOLATED row of report_constraint -all_violators must be one of them, and every check row ("(MET" /
# "(VIOLATED") of either report must parse (error otherwise).  Why (R124 [M] rgr rg6f907f1a ff_rcb, set_min_pulse_width
# stepped on one register clock pin): report_constraint lists the check at slack -1.5e-5 ns as "(MET: ignoring
# floating-point imprecision)", VIOLATED from -2.5e-5, the tolerance of qb_pt_slack_viol
proc qb_pt_pulse_viol {ty} {
    redirect -variable r { report_constraint -$ty -all_violators -nosplit }
    redirect -variable f { report_$ty -nosplit -significant_digits 10 }
    set row {^[ \t]*(\S+)(?:[ \t]+(\((?:high|low)\)))?[ \t]+(-?[0-9.]+)[ \t]+(-?[0-9.]+)[ \t]+(-?[0-9.]+)[ \t]+\((MET|VIOLATED)}
    array set V {f {} r {}}
    foreach x {f r} {
        set sec ""
        foreach l [split [set $x] "\n"] {
            if {[regexp {^[ \t]+([a-z_]+)[ \t]*$} $l -> sec]} continue
            if {![regexp {\((?:MET|VIOLATED)} $l]} continue
            if {![regexp $row $l -> pin e - - s st]} { error "qb_pt_pulse_viol $ty: unparsed check row '$l'" }
            if {$x eq "f" ? [qb_pt_neg $s] : $st eq "VIOLATED"} { lappend V($x) $sec:$pin$e }
        }
    }
    foreach c $V(f) { set in($c) 1 }
    set miss [lmap c $V(r) { if {[info exists in($c)]} continue; set c }]
    if {[llength $miss]} { error "qb_pt_pulse_viol $ty: [llength $miss] report_constraint violators not of slack < 0 in report_$ty ([lrange $miss 0 4])" }
    return [list [lsort -unique $V(f)] $r]
}
# qb_pt_pulse [<rpt>]: "min_pulse_width N min_period N" violators (qb_pt_pulse_viol), both report_constraint reports to
# <rpt>_pulse.rpt when given (qb_pt_si_checks; the ECO's pre-fix record, signoff/pt/drv_eco.tcl)
proc qb_pt_pulse {{rpt ""}} {
    lassign [qb_pt_pulse_viol min_pulse_width] w wr
    lassign [qb_pt_pulse_viol min_period] p pr
    if {$rpt ne ""} { redirect ${rpt}_pulse.rpt { puts $wr; puts $pr } }
    return "min_pulse_width [llength $w] min_period [llength $p]"
}
# qb_pt_noise_undriven_pins (after update_noise): driver pins PrimeTime holds with no model at all (check_noise "none",
# both regions; 0, or the noise count is not evidence); -1 when the report has no such row
proc qb_pt_noise_undriven_pins {} {
    redirect -variable cn { check_noise -include {noise_driver} }
    return [expr {[regexp -line {^\s*none\s+(\d+)\s+(\d+)\s*$} $cn -> a b] ? $a + $b : -1}]
}
proc qb_pt_si_checks {fh rpt {noise_state {}}} {
    # the clock pulse checks are timing results: before the noise state, which changes the port drivers (a check the
    # design has none of: n/a, qb_pt_na)
    set l [qb_pt_na [qb_pt_pulse $rpt] $fh]
    if {[llength $noise_state]} {
        puts $fh "noise_state [uplevel #0 $noise_state]"
        append l " noise_undriven_ports [qb_pt_check_count no_driving_cell]"
    }
    lassign [qb_pt_const_hold $::env(QC_CORNER)] hold cpins
    update_noise
    redirect -variable n { report_noise -all_violators -nosplit }
    redirect ${rpt}_noise.rpt { puts $n }
    set none [qb_pt_noise_undriven_pins]
    set l "noise [qb_pt_noise_viol $n] $l noise_undriven_pins $none"
    # (after the design's noise gate, which stays in the default analysis type, as the ECO's noise count)
    lassign [qb_pt_tie_noise $cpins] tg tt
    puts $fh "noise_hold constant drivers $hold; analysis_type all, each load pin in its constant's region: $tt"
    append l " $tg"
    puts $fh "signoff $l"
    puts "QB_PT_SIGNOFF $l"
}
# qb_pt_noise_viol: the violator rows of the report, structured: per "noise_region: <r>" section (above_low and
# below_high, each exactly once) the rows after its dash line up to the next blank line, each
# "<pin> (<net>) <width> <height> <slack>" with any blank run between the fields; -1 (never 0) when a region is missing or
# any row of a section does not parse, so the count always equals the number of rows the report lists (R114; hunt round
# 15 on f8f6eee: the old pattern wanted exactly one space before "(" and dropped a row it did not match, i.e. counted 0).
# Validated [M] on real violators (r94 is gone with tau10): col r87 ml_rcb 3 rows below_high -> 3 (logged "noise 3"),
# r91b ml_rcb 1 row at slack -0.00 -> 1 ("noise 1"), rgr 0 rows -> 0; seeded rows with one space / tabs count, a row
# with a field missing or a missing region gives -1
proc qb_pt_noise_viol {rpt} {
    set n 0; set reg {}; set in 0
    foreach l [split $rpt "\n"] {
        if {[regexp {^\s*noise_region:\s*(\S+)\s*$} $l -> r]} { lappend reg $r; set in 0; continue }
        if {[llength $reg] && [regexp {^\s*-{10,}\s*$} $l]} { set in 1; continue }
        if {!$in} continue
        if {[string trim $l] eq ""} { set in 0; continue }
        if {![regexp {^\s*\S+\s+\(\S+\)\s+-?[0-9.]+\s+-?[0-9.]+\s+-?[0-9.]+\s*$} $l]} { return -1 }
        incr n
    }
    return [expr {[lsort $reg] eq {above_low below_high} ? $n : -1}]
}
proc qb_pt_const_hold {corner} {
    set rec {}; set pins {above_low {} below_high {}}
    foreach l [split [exec $::env(QC_PY) -I $::QB_PT_DIR/lib_hold_res.py $::QC_LIBDIR/$::QC_LIB($corner).lib] "\n"] {
        lassign $l cell pin lv r
        set drv [get_pins -quiet -of_objects [get_cells -quiet -hierarchical -filter "ref_name==$cell"] -filter "lib_pin_name==$pin"]
        if {![sizeof_collection $drv]} continue
        # (both rails: the opposite state never occurs on a constant net, the value there only completes check_noise's count)
        foreach rail {low high} { foreach region {above below} { set_steady_state_resistance -$region -$rail $r [get_lib_pins */$cell/$pin] } }
        # (the load pins under the noise region of the constant: a tie-low net can only bump up, a tie-high net down)
        if {![dict exists {low above_low high below_high} $lv]} { error "qb_pt_const_hold: $cell/$pin level '$lv' is not low / high" }
        set rg [dict get {low above_low high below_high} $lv]
        set c [dict get $pins $rg]
        append_to_collection c [get_pins -quiet -leaf -of_objects [get_nets -quiet -segments -of_objects $drv] -filter "direction==in"]
        dict set pins $rg $c
        lappend rec "$cell/$pin [sizeof_collection $drv] x $lv $r"
    }
    return [list "[join $rec {, }] (steady-state resistance = library intrinsic_resistance, library unit)" $pins]
}
# qb_pt_noise_pins <region pins ...>: {violators text unanalysed} of load pins after update_noise, each pin in the noise
# region (above_low / below_high) it is listed under (the act pins in both; a constant net's pins only in its constant's,
# qb_pt_const_hold).  A pin is analysed in a region when PrimeTime gave it a bump (si_noise_total_bump_*); unanalysed =
# pins on a net with an aggressor (number_of_aggressors > 0) that lack a bump in a region of theirs: PrimeTime's default
# noise analysis type (violators) analyses in detail only the nets it deems potentially violating, the others get no bump
# at all (NOISE-015), so their slack is no evidence (R100).  On a constant net PrimeTime never analyses the other region
# (R125 [M] col d103 ml_rcb / ff_rcb, analysis type all: the 227 tie-low load pins have an above_low bump and none
# below_high, the tie-high one the reverse; with the tie constants not propagated, disable_case_analysis_ti_hi_lo, all
# 228 have both), so the pins listed under both regions counted all 218 tie pins with aggressors unanalysed; under its
# own region: 20 tie-low pins in the default type, 0 in type all.  Violators: negative slack per pin and region.  The
# slack of an analysed pin is judged by its kind (qb_pt_noise_kind, R130): a number violates when negative (qb_pt_neg), POSITIVE
# and screened pass, an unexpected slack makes the pin unanalysed (counted as such, so the *_unanalysed gates fail on it);
# the per-kind counts are in the text
proc qb_pt_noise_pins {rp} {
    set viol 0; set txt {}; array set all {}; array set cp {}; array set un {}
    foreach {r pins} $rp {
        set w 0.0; set wp -; set n 0; set nk {number 0 POSITIVE 0 screened 0 unexpected 0}
        foreach_in_collection p $pins {
            set nm [get_object_name $p]; set all($nm) 1
            set a [get_attribute -quiet [get_nets -of_objects $p] number_of_aggressors]
            set ag [expr {[string is integer -strict $a] && $a > 0}]
            if {$ag} { set cp($nm) 1 }
            set h [lindex [get_attribute -quiet $p si_noise_total_bump_$r] 0]   ;# {height width}
            if {![string is double -strict $h]} { if {$ag} { set un($nm) 1 }; continue }
            set s [lindex [get_attribute -quiet $p si_noise_slack_$r] 0]
            set k [qb_pt_noise_kind $s $h]; dict incr nk $k
            if {$k eq "unexpected"} { set un($nm) 1; continue }
            incr n; if {$h > $w} { set w $h; set wp $nm }
            if {$k eq "number" && [qb_pt_neg $s]} { incr viol }
        }
        lappend txt [format "%s %d of %d analysed (slack %s), worst bump %.3f V at %s" $r $n [sizeof_collection $pins] $nk $w $wp]
    }
    return [list $viol "[array size all] load pins: [join $txt {; }]; on nets with aggressors [array size cp]; unanalysed [array size un] (no bump on a net with aggressors, or an unexpected slack); violators $viol" [array size un]]
}
# qb_pt_noise_kind <slack> <bump>: the kind of the si_noise_slack_<region> PrimeTime gives a pin with a numeric total bump
# (R130; the kinds measured on a real run: a number, POSITIVE for a non-violating pin [R96, signoff/pt/drv_eco.tcl
# qb_eco_noise_guard], empty when every aggressor was screened out, bump 0): number, POSITIVE, screened (empty, bump
# exactly 0) or unexpected (any other value, or empty with a nonzero bump: no evidence of the pin's slack).  A number is
# a decimal one: Tcl's string is double also takes NaN, Inf and hex (0x1F), which are no slack
proc qb_pt_noise_kind {s h} {
    if {[regexp {^[-+]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][-+]?[0-9]+)?$} $s]} { return number }
    if {$s eq "POSITIVE"} { return POSITIVE }
    if {$s eq "" && $h == 0.0} { return screened }
    return unexpected
}
# qb_pt_noise_detail <region pins ...>: qb_pt_noise_pins after a detailed noise analysis of every net (set_noise_parameters
# -analysis_type all), so each listed pin on a net with an aggressor has its bump (R100 the act pins, R125 the tie-net
# pins: the default type left 20 of them without one).  The session stays in type all; the caller returns to the default
# (violators) where its noise counts and fixes need it (signoff/pt/drv_eco.tcl qb_eco_signoff_noise_count)
proc qb_pt_noise_detail {rp} {
    set_noise_parameters -analysis_type all
    update_noise
    return [qb_pt_noise_pins $rp]
}
# qb_pt_tie_noise <region pins ...> (qb_pt_const_hold's): {"tie_noise N tie_noise_unanalysed N" text}, the gate counts of
# the constant drivers' load pins (sign-off qb_pt_si_checks, ECO signoff/pt/drv_eco.tcl qb_eco_signoff_noise_count)
proc qb_pt_tie_noise {rp} {
    lassign [qb_pt_noise_detail $rp] v t u
    return [list "tie_noise $v tie_noise_unanalysed $u" $t]
}
