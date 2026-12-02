# Shared Tcl of every ICC2 step (flow/icc2/<step>.tcl; run by common/env.sh qb_icc2 from blocks/<b>/run.sh).
# Environment: QC_FLOW (flow/tsmc65, set by its common/tool.sh), QB_ICC2_CFG (block config, e.g. blocks/col/icc2.cfg),
#   QB_ICC2_RUN (run dir: <run>/<top>.nlib design library, rpt/, out/), QC_BUILD, QB_ICC2_CORES (common/env.sh).
# Kit facts come from the flow/tsmc65 site files (site.tcl: libraries, tf, TLU+; site/pnr.tcl: LEF, GDS, cells, layers).
#   ::QB_DBU            database units / um = the tech file's lengthPrecision (NDM, design library, GDS; R77)
#   qb_open <from> <to> open the design library, copy block label <from> to <to> (from = to: reopen it), make it current,
#                       qb_timer
#   qb_timer            timer options of every design step: CCS receiver capacitance in delay / slew / max_cap
#                       (time.enable_ccs_rcv_cap, default false: ICC2 then loads nets with the NLDM pin cap while
#                       PrimeTime uses the CCS receiver model of the same _ccs.db, R55: 0.06 vs 0.09 pF on n1690)
#                       and crosstalk (time.si_enable_analysis, default false; R59 route_opt ran without SI, ROPT-002,
#                       and the SPEF had no coupling capacitance): SI delta delays in route_opt / eco timing, extraction
#                       keeps the coupling capacitances, so outputs.tcl writes a coupled SPEF (PT sign-off runs SI too);
#                       the OCV derate of common/derate.tcl (late 1.05 / early 0.95) on every scenario
#                       and, with P(VIRTUAL_FILL) 1, qb_virtual_fill
#   qb_virtual_fill     emulated floating dummy metal in ICC2 extraction (R96, opt-in P(VIRTUAL_FILL); below)
#   qb_preroute on|off  pre-route correlation (R98, opt-in P(PREROUTE_CAP_SCALE) / P(PREROUTE_SETUP_MARGIN); below):
#                       virtual-route cap scale (late and early: one per corner, ICC2 NEX-026) + extra setup uncertainty
#                       for place_opt / clock_opt, off from route
#   qb_done <step> [as] dont_use gate (common/lib_cells.tcl qb_dont_use_gate, R77: no QC_DONT_USE lib cell usable, no
#                       instance of one), drive-model cancellation re-measured (qb_io_drv_check: gated from cts on,
#                       logged at place), save (as 1: save the current block as label <step>, the init step), log the
#                       step end in <run>/summary.txt, QB_ICC2_DONE marker for the wrapper
#   qb_io_load          per-bit IO loads: P(IO_LOAD) = {measure apply} procs of P(IO_BUDGET)
#                       (command prefixes; column: blocks/col/io_budget.tcl qb5_io_caps act / qb5_io_load act_o, act_o[b] = own act[b] net;
#                       act source: blocks/act/io_budget.tcl qb7_col_caps_icc2, act[b] = column 0's act[b] net from its record),
#                       called per scenario on the current timing (placement estimate or routed); cts.tcl, route.tcl;
#                       then P(IO_DRV) = {in out to [bounds]} the chain drive model of the inputs (R138, column: act[b]
#                       driven by the own act_o[b] QB5_FT, blocks/col/io_budget.tcl qb5_io_drv_*), two measure / apply
#                       rounds, residual logged, then the drive delay cancelled and gated in every scenario
#   qb_io_lat <step>    compute_clock_latency (I/O latency = median sink latency, derated per check: R77, below) + log
#   qb_qor <step>       QoR lines (cells, utilization, DRV count, WNS / TNS / NVE per scenario) + rpt/<step>_{qor,drv}.rpt
#   qb_line <text>      append a line to <run>/summary.txt (and the log)
#   qb_antenna_rules    kit antenna rules (cts / route / eco via qb_route_setup, abstract.tcl): defined once per design
#                       library, then the stored ones checked against their record (R111)
#   qb_route_setup      routing options of route.tcl / eco.tcl: kit antenna rules, antenna-aware detail routing with
#                       ANTENNA diodes, port nets checked with a minimum outside gate (no ZRT-311), timing-driven
#                       global / track / detail routing, redundant via insertion after every detail route (R71)
#   qb_feedthru_ndr     fixed-driver port nets P(FEEDTHRU) on a spacing NDR P(FEEDTHRU_NDR) (R74, route.tcl; the column's act_o)
#   qb_fillers <step>   decap (DCAP*, removed where they violate) then metal-free FILL* cells in every empty site, then
#                       the poly density bound (R134, qb_po_dn: DCAP -> FILL down to QB_PO_DN_MAX; below)
#   qb_route_close <step> [passes]  route closure (check_routes, route_detail on the stored DRCs, at most <passes> passes)
#                       + hard gate (check_routes / check_lvs -check_child_cells true all 0) -> rpt/<step>_check_{routes,
#                       lvs}.rpt, one summary line per pass and one for the gate (R92; route.tcl, eco.tcl)
#   qb_hold_reserve     netlist-targeted hold-cell reservation (R87, P(HOLD_RESERVE); place.tcl)
#   qb_isolate_ports    port isolation buffers by ICC2 set_isolate_ports (place.tcl before place_opt): the input ports of
#                       P(ISOLATE) (R88) and, in every block, each output port whose net has an internal load (R137,
#                       qb_isolate_out_set: derived from the netlist)
#   qb_isolate_magnet   isolation buffers pulled to their port terminals (magnet_placement, legalize_only; place.tcl)
#   qb_isolate_report <step>  isolation gate (no output port net with an internal load, every block, R137; each loaded
#                       P(ISOLATE) port drives exactly one buffer, no unloaded one but the declared P(ISOLATE_UNLOADED),
#                       R114) + count / area / stub
#   qb_flatten          logical hierarchy flattened at init (R91, ungroup_cells -all -flatten; init.tcl) + gate
#   qb_eco_names <chg>  PT change-list gate (R89 / R91, eco.tcl): every cell / net / pin / port the change list names
#                       exists, lib cells applied, every new cell = PT's new-cell record (lib cell, load pins); counts +
#                       rpt/eco_names.rpt
#   qb_eco_route_resolve <chg> <out>  the change list as eco.tcl sources it: every add_buffer_on_route buffer PT left
#                       on layer 0 put on the nearest routed wire of its net (R95), and every point where ICC2 would give
#                       the buffer other loads than PT's record moved onto the route edge that isolates PT's loads (R101,
#                       qb_eco_route_tree / _cut / _edge: geometric route tree of the input label; several buffers on
#                       one net in change-list order, each on the tree the ones before it left, R112; no such edge:
#                       insert_buffer on PT's load pins at PT's location, R112 fallback), and PT's follow-on
#                       set_cell_location of every add_buffer_on_route buffer dropped (R108: the buffer stays on its
#                       route point); returns <out>
#   qb_eco_abor_where / qb_eco_abor_report <step> <where>  each add_buffer_on_route buffer's centre vs its route point
#                       (eco.tcl: placed, then legalised; R108)
#   qb_eco_nets <chg>   ECO route nets (R105, eco.tcl): the non-PG nets on the pins of every cell the change list sizes,
#                       moves or creates -> {cells nets}
#   qb_eco_noise_ndr <lst> <rec> <label>  spacing rule qb_noise on PrimeTime's unfixable noise victim nets (R116, eco.tcl),
#                       their routes removed for route_eco; the nets ruled -> <rec>, one summary line
#   qb_pg_check <step>  PG pin gate (R67; floorplan.tcl, abstract.tcl): the VDD / VSS terminals are exactly the straps of
#                       the chip PG grid's pin layer (floorplan/pg_grid.tcl ::QB_PG_PIN): that layer only, strap width,
#                       each across the whole die, low edges = qb_pg_expect of the core (VSS at core + offset, VDD at
#                       + pitch / 2, pitch); error otherwise, one summary line
#   qb_pg_connect <step>  PG connectivity gate (R109; route.tcl, eco.tcl): check_pg_connectivity with the standard-cell
#                       pins, no floating object, every standard-cell PG pin on a net; error otherwise, one summary line
#   qb_lef_grid         kit routing grid {layer {direction pitch offset}} of the LEF (site/pnr.tcl QC_PNR_LEF; R92)
#   qb_track_check <step> <signal ports>  track gate (R92; floorplan.tcl): track phase against the rows = LEF OFFSET on
#                       every LEF grid layer, every signal pin on a track of its layer; error otherwise, one summary line
#   qb_legality <step>  placement legality gate (R92; place.tcl, cts.tcl, eco.tcl; route.tcl R107; eco.tcl after its
#                       fillers too, R111): check_legality TOTAL, cell overlaps and
#                       verdict parsed from its report; error on any violation or an unparsed report
#   qb_ndm              the standard-cell NDM of the kit state it is built from (R92; libs.tcl, init.tcl): its name
#                       carries a key of the LEF, the tech file, the corner .db set, libs.tcl, the diode cell and the
#                       ICC2 release
set ::QBF [file normalize [file dirname [info script]]/..]
set ::QC_BUILD $::env(QC_BUILD)
source $::env(QC_FLOW)/common/lib.tcl
source $::env(QC_FLOW)/site/pnr.tcl
source $::QBF/common/lib_cells.tcl
source $::QBF/common/kit.tcl
source $::QBF/common/limits.tcl
source $::QBF/common/act_chain.tcl   ;# (qb_act_in_commit: the flow commit of produced data, qb_poly_table)
source $::QBF/common/eco_changes.tcl
source $::env(QB_ICC2_CFG)
set ::R $::env(QB_ICC2_RUN)
# database unit (R77): the tech file's lengthPrecision (tsmcn65_9lmT2.tf: 1000 / um, the kit's "1nm as layout database
# unit" guideline, CLN65GP DR TN65CLDR001 3.7.1.1, and the Calibre decks' PRECISION 1000) for the NDM (libs.tcl), the
# design library (init.tcl) and the GDS (outputs.tcl).  Before R77 the NDM took ICC2's default 10000, the design library
# followed it, and write_gds -units 1000 warned of lost precision (LIB-058).  The NDM name carries it (the 10000 NDM of
# earlier runs stays readable for their libraries).
set _h [open $::QC_TF]; regexp {lengthPrecision\s*=\s*(\d+)} [read $_h] -> ::QB_DBU; close $_h
set ::QB_LIB $::R/$P(TOP).nlib
file mkdir $::R/rpt $::R/out
# Repeatability (R109 [M], rgr pnr, same tree / knobs / inputs): multithreaded runs are not run-to-run repeatable, and
# ICC2's own options do not make them so: 16 cores, defaults: rgf51c41ba / bb (tau14) differ from place_opt's global route
# on (place.log 32160.15 vs .14 um, cts.log M4 789.57 vs .56); 16 cores with place_opt / refine_opt / clock_opt
# .flow.repeatability true and route.global.deterministic on (man: repeatable with the same thread count): x109det_a / b
# (tau08) differ too (place.log 33651.32 vs .33 um, route DEF / netlist / QoR differ), runtime as the default; 1 core:
# x109one_a (tau04) = x109one_b (tau14), route DEF, netlist and QoR identical, place / cts / route wall 8:28 vs 4:13 at 16
# cores.  Cores = QB_ICC2_CORES, a knob: the regression block runs on 1 (R110, blocks/rgr/rgr.env) and common/regress.sh
# compares its route netlist / DEF md5 with the reference as well as gate sets and verdicts.
if {[info commands set_host_options] ne ""} { set_host_options -max_cores $::env(QB_ICC2_CORES) }

proc qb_line {t} {
    puts "QB_ICC2 $t"
    set f [open $::R/summary.txt a]; puts $f $t; close $f
}
proc qb_open {from to} {
    global P
    open_lib $::QB_LIB
    # (open_lib opens no block: from = to needs open_block, R60; copy_block leaves the copy open)
    if {$from ne $to} { copy_block -from_block $P(TOP)/$from -to_block $P(TOP)/$to -force; current_block $P(TOP)/$to } \
    else { open_block $P(TOP)/$to }
    link_block
    qb_timer
}
source $::QBF/common/derate.tcl
source $::QBF/floorplan/pg_grid.tcl
proc qb_timer {} {
    set_app_options -name time.enable_ccs_rcv_cap -value true
    set_app_options -name time.si_enable_analysis -value true
    # OCV derate (common/derate.tcl) on every scenario's corner (none yet in init before create_scenario: init.tcl
    # calls qb_timer again after them)
    if {![sizeof_collection [get_scenarios -quiet]]} return
    set s0 [current_scenario]
    foreach_in_collection s [get_scenarios] { current_scenario $s; qb_derate }
    current_scenario $s0
    qb_virtual_fill
}
# Virtual metal fill (opt-in P(VIRTUAL_FILL) 1; qb_timer, so every step from place_opt to the eco step's QoR): ICC2's
# pre- / post-route extractor emulates floating dummy metal (set_extraction_options -virtual_metalfill_extraction floating,
# a parameter file of "<layer> <fill_width> <fill_space>" lines; fill_space = fill-to-route spacing, man page: only
# fill_width and fill_route_w_spacing are used).  Why: ICC2 routes and optimises without fill, the Calibre dummy metal is
# added for sign-off only (extract.tcl, real fill read as DEF FILLS), so route_opt / the ECO never saw 5-7 ps that
# PrimeTime sees.  R96 [M] rgr (qb_lane_n) route label, wcl setup: ICC2 7 violators, PrimeTime (fill-aware SPEF) 23,
# ICC2 with the same fill DEF 22; per endpoint fill ground cap -4.4 to -5.5 ps, fill-induced SI delta up to -2.1 ps,
# PT-vs-ICC2 SI engine -0.4 to -2.1 ps, the rest within 0.1 ps.  Rule (all layers the block fill covers, M1 - M7:
# signoff/calibre/fill_blk.sed, no DM8 / DM9): fill width 1.2 um, fill-to-route 1.5 um, from the kit deck
# (Dummy_Metal_Calibre_65nm.22c, x = 1..7: medium dummy 1.2 um side WMx_302 / LMx_302, big dummy to real metal
# DMx_303 = 1.5) and calibrated on 3 rgr route labels (p26r, vf1a, vf1b), slack of the worst wcl endpoints against
# ICC2's own real-fill extraction / PrimeTime: mean -2.0 / -0.8, -1.1 / +0.3, -0.4 / -0.1 ps (violators 23 vs 22 / 23,
# 6 vs 6 / 6, 18 vs 18 / 18).  Rejected: 2.0 / 1.5 (big dummy alone) +0.4, +0.4, +2.7 ps (vf1b 8 violators vs 18);
# 0.5 / 0.3 (small dummy) -26 ps on p26r (emulation fills every route edge, the deck stops at its density targets).
# extract.tcl turns it off (real Calibre fill there).  Alternatives not taken: real Calibre fill read before route_opt
# goes stale with every route_opt / ECO change (fill shapes become routing obstructions, a Calibre run per step);
# signoff_create_metal_fill needs an IC Validator runset (the kit deck is Calibre).
set ::QB_VFILL_LAYERS {M1 M2 M3 M4 M5 M6 M7}
set ::QB_VFILL_RULE   {1.2 1.5}
proc qb_virtual_fill {} {
    global P
    if {![info exists P(VIRTUAL_FILL)] || !$P(VIRTUAL_FILL)} return
    set fn $::R/virtual_fill.txt
    set h [open $fn w]; foreach l $::QB_VFILL_LAYERS { puts $h "$l $::QB_VFILL_RULE" }; close $h
    set_extraction_options -virtual_metalfill_extraction floating -virtual_metalfill_parameter_file $fn
    puts "QB_ICC2 virtual_fill floating $::QB_VFILL_LAYERS width / fill-to-route $::QB_VFILL_RULE um"
}
# Pre-route correlation (R98, opt-in P(PREROUTE_CAP_SCALE) and / or P(PREROUTE_SETUP_MARGIN); place.tcl, cts.tcl on,
# route.tcl off).  Why [M] (rgr qb_lane_n 2.5 ns vf2b / ref27, column 6.5 ns; wcl setup): place_opt and clock_opt close
# wcl to exactly 0 against the virtual-route estimate, then route_auto loses per path -160 to -216 ps on rgr (routed net
# capacitance 6-13 % above the estimate on the long D1 chains, -108 to -150 ps of cell delay; SI delta -41 to -49 ps,
# none pre-route; virtual fill on real routes about -12 ps; wire RC detours, cell changes, skew about 0) and
# -100 to -120 ps on the column, which only its 140-150 ps of CTS-time slack absorbs.  route_opt then stopped at
# -17 ps (rgr vf2b) and the sign-off ECO could not fix the rest.
#   capacitance: the estimate is corrected, not margined: ICC2's virtual-route late capacitance scale
#   (set_extraction_options -late_vr_horizontal_cap_scale / -late_vr_vertical_cap_scale, man Q-2019.12-SP2: "virtual
#   route (vr) ... capacitance scaling factor", per corner) on every corner.  It acts on virtual routes only: [M] vf2b
#   route label wcl -18.8 ps at 1.0 and 1.3 alike; it is saved with the block, so route.tcl resets it to 1.0.  Value [M]
#   vf2b cts label vs its route_auto label without SI, 40 worst routed endpoints (routed minus estimate): 1.0 mean -79.6 /
#   median -64.1 ps, 1.1 -38.1 / -30.0, 1.15 -16.2 / -17.3, 1.2 +5.7 / -5.6, 1.3 +50.0 / +41.0 -> 1.2 (fill included).
#   Not taken: RDE (opt.common.enable_rde, a global-route extraction table from place_opt final_opto on) is made for
#   <= 16 nm ("auto" infers the node) and its correction is not set by us; route-aware estimation (opt.common.
#   use_route_aware_estimation) models layer resistance spread, which detours / RC show to be ~0 here; a flat
#   -late_cap_scale would also scale the routed extraction of route_opt / ECO / sign-off SPEF.
#   SI: no pre-route coupling to correct (ICC2 has no pre-route SI estimate), so a stage-specific margin: setup clock
#   uncertainty = QC_UNC_SETUP + P(PREROUTE_SETUP_MARGIN) in every scenario for place_opt / clock_opt, QC_UNC_SETUP again
#   from route_auto on (the Synopsys reference-flow practice of extra pre-route uncertainty that is removed for route_opt).
#   Size: the routed SI delta, [M] -41 to -49 ps per worst rgr path, -30 ps mean of the 40 worst after the 1.2 scale.
#   Early (hold) analysis gets the same scale (R104): ICC2 keeps one virtual-route scaling per parasitic tech and
#   temperature (man NEX-026), i.e. per corner here, so with the late scale alone every timing update warned "Ignore
#   corner <c> EARLY vr scaling, will use corner <c> LATE vr scaling" ([M] rgr rg4a92633a: 3906 lines in place.log, 2700
#   in cts.log) and analysed hold at 1.2 too ([M] tau14 ab104b cts label, late 1.2 + early 1.0: report_qor = the one at 1.2 /
#   1.2).  So early is set to the same value explicitly and read back with late: the line says what ICC2 does.  Cost
#   [M] rgr A/B on tau14 (ab104a = this flow, ab104b = scale 1.0, P(PREROUTE_SETUP_MARGIN) kept): hold at the cts label
#   re-timed at 1.0 vs 1.2: ab104a 4 vs 2 endpoints < 0, worst -3.9 vs -0.8 ps, 120 vs 106 within 10 ps, i.e. pre-route
#   hold looks 1.5 - 3 ps better; route_opt then adds 5 hold cells (ab104b 2), clock_opt 54 (ab104b 68): 59 vs 70 in
#   all; PrimeTime hold at the route label 0 in 9 corners in both, and no ECO hold change (rg4a92633a: 2 size_cell, setup
#   only; ab104b's ECO stopped on a wcl setup endpoint, 2 -> 1 -> 1, hold 0 every round).  Negligible, so kept: no
#   per-mode or per-stage vr scaling exists in Q-2019.12-SP2 (set_extraction_options is per corner; early = late is
#   forced), and route_opt fixes hold on real routes at 1.0 (qb_preroute off).
# Hold, PrimeTime (fill-aware SPEF of real routes) and every routed stage keep their own constraints.
# qb_preroute on|off: apply / remove, then read back per corner / scenario (error unless in force) and one summary line.
proc qb_preroute {mode} {
    global P
    set cs [expr {[info exists P(PREROUTE_CAP_SCALE)] ? $P(PREROUTE_CAP_SCALE) : ""}]
    set sm [expr {[info exists P(PREROUTE_SETUP_MARGIN)] ? $P(PREROUTE_SETUP_MARGIN) : ""}]
    if {$cs eq "" && $sm eq ""} return
    if {($cs ne "" && $cs < 1.0) || ($sm ne "" && $sm < 0)} { error "qb_preroute: P(PREROUTE_CAP_SCALE) '$cs' < 1 or P(PREROUTE_SETUP_MARGIN) '$sm' < 0" }
    set on [expr {$mode eq "on"}]
    # the sign-off setup uncertainty (R103: the limit itself; before, the value of the frozen DC SDC, which init's qb_sdc
    # now checks against it)
    set us [qb_limit QC_UNC_SETUP]
    set x [expr {$on && $cs ne "" ? $cs : 1.0}]
    set u [expr {$on && $sm ne "" ? $us + $sm : $us}]
    set_extraction_options -corners [get_corners *] -late_vr_horizontal_cap_scale $x -late_vr_vertical_cap_scale $x \
        -early_vr_horizontal_cap_scale $x -early_vr_vertical_cap_scale $x
    set s0 [current_scenario]; set bad {}; set ur {}
    foreach_in_collection s [all_scenarios] {
        current_scenario $s
        set_clock_uncertainty -setup $u [all_clocks]
        set v [lsort -unique [get_attribute [all_clocks] setup_uncertainty]]
        lappend ur $v
        if {[llength $v] != 1 || abs($v - $u) > 1e-9} { lappend bad "[get_object_name $s] setup_uncertainty '$v'" }
    }
    current_scenario $s0
    set xr {}
    foreach_in_collection c [get_corners *] {
        redirect -variable r { report_extraction_options -corners $c }
        foreach k {late_vr_horizontal_cap_scale late_vr_vertical_cap_scale early_vr_horizontal_cap_scale early_vr_vertical_cap_scale} {
            set v [expr {[regexp "$k = (\\S+)" $r -> v] ? $v : "NA"}]
            lappend xr $v
            if {![string is double -strict $v] || abs($v - $x) > 1e-9} { lappend bad "[get_object_name $c] $k '$v'" }
        }
    }
    qb_line "preroute $mode: virtual-route cap scale late = early $x (P(PREROUTE_CAP_SCALE) '$cs'; read back late + early [lsort -unique $xr] in [sizeof_collection [get_corners *]] corners), setup uncertainty $u ns (QC_UNC_SETUP $us + P(PREROUTE_SETUP_MARGIN) '$sm' [expr {$on ? "on" : "off"}]; read back [lsort -unique $ur] in [sizeof_collection [all_scenarios]] scenarios)"
    if {[llength $bad]} { error "qb_preroute $mode: not in force: [lrange $bad 0 3]" }
}
proc qb_io_load {} {
    global P
    if {![info exists P(IO_LOAD)]} return
    lassign $P(IO_LOAD) measure apply
    source $P(IO_BUDGET)
    update_timing
    set s0 [current_scenario]
    # every scenario measured before the first set_load (it invalidates the timing and clears the net parasitics)
    foreach_in_collection s [get_scenarios] {
        current_scenario $s
        # port max_rise_load_cap of an input port = its net's pin + wire capacitance (R64 [M]: = PrimeTime's net
        # total_capacitance_max on the routed r62 block, 0.067407 pF act[0] ss)
        set m([get_object_name $s]) [{*}$measure {apply {p {get_attribute $p max_rise_load_cap}}}]
    }
    foreach_in_collection s [get_scenarios] {
        current_scenario $s
        redirect -variable r { {*}$apply $m([get_object_name $s]) }
        qb_line "io_load [get_object_name $s]: [lindex [regexp -inline -line {QB.*_LOAD.*$} $r] 0]"
    }
    # chain drive model of the inputs (R138; P(IO_DRV) = {<in> <out> <to> [<bounds command>]}, blocks/col/io_budget.tcl
    # qb5_io_drv_*: <in>[b] driven by the own <out>[b] driver with its own input slew and <out>[b] wire; column: act / act_o,
    # the act chain's bounds), after the loads: two rounds of every scenario measured, then applied (the second logs how
    # far the first moved the driver slews; PrimeTime iterates to its fixed point at sign-off, col_blk.tcl), then the
    # drive delay cancelled per bit / edge / active check type (every scenario measured, then set) and re-measured: an
    # error unless |port arrival - budget| <= QB5_DRV_CANCEL in every scenario
    if {[info exists P(IO_DRV)]} {
        lassign $P(IO_DRV) in out to bcmd
        set bd [expr {$bcmd eq "" ? {1 1 1} : [{*}$bcmd]}]
        foreach i {1 2} {
            update_timing
            foreach_in_collection s [get_scenarios] { current_scenario $s; set t([get_object_name $s]) [qb5_io_drv $out] }
            set d 0.0
            foreach_in_collection s [get_scenarios] {
                set n [get_object_name $s]; current_scenario $s
                if {[info exists t0($n)]} { set d [expr {max($d, [qb5_io_drv_diff $t0($n) $t($n)])}] }
                redirect -variable r { qb5_io_drv_apply $in $t($n) $bd }
                qb_line "io_drv $i $n: [lindex [regexp -inline -line {QB5_IO_DRV .*$} $r] 0]"
            }
            if {$i > 1} { qb_line [format "io_drv residual %.5f ns (driver slews, round 2 vs 1, max over scenarios)" $d] }
            array set t0 [array get t]
        }
        update_timing
        foreach_in_collection s [get_scenarios] {
            set n [get_object_name $s]; current_scenario $s
            set bud($n) [qb5_io_drv_budget $in]; set dl($n) [qb5_io_drv_delays $in $to]
        }
        foreach_in_collection s [get_scenarios] { set n [get_object_name $s]; current_scenario $s; qb5_io_drv_set $in $dl($n) $bud($n) }
        qb_io_drv_check cancel 1
    }
    current_scenario $s0
}
# qb_io_drv_check <tag> <gate>: the drive-delay cancellation of P(IO_DRV) re-measured in every scenario against the
# budget (qb5_io_drv_budget), one "io_drv <tag> <scenario>" line each; <gate> 1: an error when a residual exceeds
# QB5_DRV_CANCEL.  qb_io_load (tag cancel) and every label save from CTS on (qb_done, tag label <step>; R138: clock_opt
# replaced the drivers the CTS model was measured on, [M] r138y cts label residual 0.70 ps func_wcl while the in-step gate
# had passed); at the place label (no drive model yet: the residual is the bare drive delay) logged only; init / floorplan not measured
proc qb_io_drv_check {tag gate} {
    global P
    if {![info exists P(IO_DRV)]} return
    source $P(IO_BUDGET)
    set in [lindex $P(IO_DRV) 0]; set to [lindex $P(IO_DRV) 2]
    set s0 [current_scenario]
    update_timing
    foreach_in_collection s [get_scenarios] {
        set n [get_object_name $s]; current_scenario $s
        set bud [qb5_io_drv_budget $in]
        set res [qb5_io_drv_resid [qb5_io_drv_delays $in $to] $bud]
        qb_line [format "io_drv %s %s: %s budget -max %.4f -min %.4f, checks {%s}, residual %.6f ns%s" $tag $n $in {*}$bud [qb5_io_drv_types] $res [expr {$gate ? "" : " (not gated: no drive model before CTS)"}]]
        if {$gate} { qb5_io_drv_gate $in $res }
    }
    current_scenario $s0
}
# IO latency of the propagated clock (cts.tcl, route.tcl): compute_clock_latency sets the I/O ports' ideal clock latency
# to the sinks' median latency, and ICC2 derates it per check like any clock path (R77 [M] r75 route label, func_ss
# act[739] -> act_o[739]: launch 0.74 = late, capture 0.66 = early, vs PrimeTime's p50 late / early register clock
# arrival 0.737 / ~0.667): input -max + late, output -max - early, input -min + early, output -min - late, which
# PrimeTime applies explicitly (signoff/pt/col_blk.tcl, blocks/col/io_budget.tcl).  qb_io_lat <step>: compute_clock_latency
# + one line per IO side of that latency (launch / capture, setup and hold scenario).  Then P(IO_MIN) = {measure apply}
# (column: blocks/col/io_budget.tcl qb5_act_o_lat_icc2 / qb5_act_o_min_icc2, R78): every hold scenario func_<c> measured,
# then each applied: output -min constraints measured on this latency (column: act_o -min = capture latency - (early
# latency + H - U_hold), the act chain's guarantee common/act_chain.tcl qb_act_out_min, R108).
# The values stay per scenario (a recurring hunt suspicion, "per-scenario IO delays may collapse in ICC2's one mode"):
# MEASURED R103 / hunt round 8, column act_o -min per hold scenario ff 0.0458, ff_rcb 0.0484, ml 0.0399, ml_rcb 0.0447;
# rgr x[0] min input delay ff 0.0313, ml 0.0351, tt 0.0465, ss 0.0754, wcl 0.0810 (init.tcl, where the delays are
# applied; its "init io_delay <scenario>" lines read them back per scenario, R114).  The io_min lines below are this
# step's per-scenario evidence.
proc qb_io_lat {step} {
    global P
    # (R85, PI decision 2) the register set and value per corner logged: "io pair regs" is the one IO latency definition,
    # PrimeTime measures the same set (signoff/pt/io_lat.tcl qb_io_reg_clock_pins)
    redirect -variable ccl { compute_clock_latency -verbose }
    foreach {- e l c u n} [regexp -all -inline -line {^\S+\s+Yes\s+([0-9.]+)\s+[0-9.]+\s+([0-9.]+)\s+[0-9.]+\s+(\S+)\s+\S+\s+\S+\s+(.*?)[ \t]+(\d+)[ \t]*$} $ccl] {
        qb_line "io_lat $step ccl $c early $e late $l using '$u' regs $n"
    }
    set s0 [current_scenario]
    if {[info exists P(IO_MIN)]} {
        lassign $P(IO_MIN) measure apply
        set hs [get_scenarios -filter hold==true]
        foreach_in_collection sc $hs { current_scenario $sc; set m([get_object_name $sc]) [$measure] }
        foreach_in_collection sc $hs {
            current_scenario $sc; set n [get_object_name $sc]
            qb_line "io_min $step $n [$apply $m($n)]"
        }
    }
    # launch / capture clock network delay of one port-to-port path P(IO_PAIR) = {from to} of the block config (column:
    # act[0] -> act_o[0]), logged; blocks without one skip it
    if {[info exists P(IO_PAIR)]} {
        lassign $P(IO_PAIR) pf pt
        foreach sc [list [lindex [get_object_name [get_scenarios -filter setup==true]] 0] [lindex [get_object_name [get_scenarios -filter hold==true]] 0]] dt {max min} {
            current_scenario $sc
            redirect -variable r { report_timing -nosplit -significant_digits 4 -delay_type $dt -scenarios $sc -from [get_ports $pf] -to [get_ports $pt] }
            set v [lmap {- x} [regexp -all -inline -line {^\s*clock network delay \((?:ideal|propagated)\)\s+(-?[0-9.]+)} $r] { set x }]
            qb_line "io_lat $step $sc $dt $pf -> $pt clock network delay launch / capture $v"
        }
    }
    current_scenario $s0
}
# one QoR line: setup WNS / TNS / violators per scenario, hold WNS per scenario, DRV counts, utilization
proc qb_qor {step} {
    redirect -variable q { report_qor -summary -nosplit }
    redirect $::R/rpt/${step}_qor.rpt { report_qor -summary -nosplit }
    redirect -variable c { report_constraints -all_violators -max_transition -max_capacitance -scenarios [all_scenarios] -nosplit }
    redirect $::R/rpt/${step}_drv.rpt { puts $c }
    set u NA
    if {[sizeof_collection [get_site_rows -quiet]]} { redirect -variable ru { report_utilization }; regexp {Utilization Ratio:\s*([0-9.]+)} $ru -> u }
    qb_line "$step [clock format [clock seconds] -format %T -gmt 1] cells [sizeof_collection [get_flat_cells]] util $u drv_violations [expr {[regexp {Total number of violation\(s\):\s*(\d+)} $c -> n] ? $n : "NA"}]"
    foreach l [split $q "\n"] { if {[regexp {\((Setup|Hold)\)|^\s*Context} $l]} { qb_line "  $l" } }
}
proc qb_done {step {as 0}} {
    global P
    # ("dont_use <label> ...": every caller's <step> is the block label it saves, init .. route, eco, eco2, ...; R109
    # signoff/verdict.py gates the lines of the labels out/ was built through)
    qb_line [qb_dont_use_gate $step 1]
    if {$step ni {init floorplan}} { qb_io_drv_check "label $step" [expr {$step ne "place"}] }
    if {$as} { save_block -as $P(TOP)/$step } else { save_block }
    save_lib
    qb_line "$step done [clock format [clock seconds] -format %T -gmt 1]"
    puts "QB_ICC2_DONE $step"
}
# kit antenna rules (Milkyway clf antennaRule_n65_<n>lm.tcl, common/kit.tcl qb_antenna_rule_file: kit role antenna_rule): the file is ICC1 Tcl, so the Milkyway library argument and
# its set_parameter / current_mw_lib / report lines are dropped.  They are stored in the design library (R111 [M]: the
# comment said "not stored with the block (R67: none in a reopened library)", but every step after the first definition
# re-defined them over themselves, rg5cf6581a route.log / eco.log / abstract.log 28 LMUI-037 "Multiple antenna layer
# rules ... overwrite" each, cts.log 0; a copy of x109one_a's library: report_antenna_rules of the place, cts and route
# blocks identical to rpt/antenna_rules.rpt of their definition in cts, place saved before cts, i.e. library-level).
# So the first step that needs them (cts via qb_route_setup) defines them when the library has none and records their
# report in rpt/antenna_rules.rpt; every later step (route, eco, abstract) uses the stored ones and fails unless their
# report equals that record.
proc qb_antenna_rule_rows {r} { regexp -all -line {^\s*\S+\s+(?:INTERCONNECT|VIA_CUT)\s} $r }   ;# layer rule rows of a report
proc qb_antenna_rules {} {
    set f $::R/rpt/antenna_rules.rpt
    redirect -variable r { report_antenna_rules }
    if {![qb_antenna_rule_rows $r]} {
        set af [qb_antenna_rule_file]
        set fh [open $af]; set t [read $fh]; close $fh
        regsub -all -line {^\s*(set_parameter|set lib|remove_antenna_rules|report_antenna_rules).*$} $t {} t
        regsub -all {(define_antenna_(?:layer_)?rule)\s+\$lib} $t {\1} t
        uplevel #0 $t
        redirect -variable r { report_antenna_rules }
        set h [open $f w]; puts -nonewline $h $r; close $h
        qb_line "antenna_rules defined from [file tail $af]: [qb_antenna_rule_rows $r] layer rule rows (rpt/antenna_rules.rpt)"
        return
    }
    set d [expr {[file exists $f] ? [exec cat $f] : ""}]
    if {[string trim $r] ne [string trim $d]} { error "qb_antenna_rules: the library's stored antenna rules differ from rpt/antenna_rules.rpt of their definition (or it is missing)" }
    qb_line "antenna_rules stored in the library: [qb_antenna_rule_rows $r] layer rule rows = rpt/antenna_rules.rpt"
}
# port nets (R67): Zroute skips the antenna check of a port net whose outside gate is unknown (route.detail.
# default_port_external_gate_size -1: ZRT-311 on the cd / clk / rst_n port nets of r65), so the port's outside is one
# gate of the smallest gate area of the cell LEF (the most conservative ratio: area / gate) and no outside diode
# (port_antenna_mode float, the default); the top-side metal is the top router's, from the abstract's PARTIAL data
proc qb_route_setup {} {
    qb_antenna_rules
    set fh [open $::QC_PNR_LEF]; set l [read $fh]; close $fh
    set g {}; foreach {- v} [regexp -all -inline {ANTENNAGATEAREA\s+([0-9.eE+-]+)} $l] { if {$v > 0} { lappend g $v } }
    set gmin [tcl::mathfunc::min {*}$g]
    set_app_options -name route.detail.default_port_external_gate_size -value $gmin
    qb_line "route_setup port external gate size $gmin (min ANTENNAGATEAREA of [llength $g] cell-LEF values)"
    set_app_options -name route.detail.antenna -value true
    set_app_options -name route.detail.insert_diodes_during_routing -value true
    set_app_options -name route.detail.diode_libcell_names -value [lindex $::QC_PNR_DIODE 0]
    foreach o {route.global.timing_driven route.track.timing_driven route.detail.timing_driven} { set_app_options -name $o -value true }
    # crosstalk at route time (R74; Synopsys RM route settings, needs time.si_enable_analysis of qb_timer): crosstalk-
    # driven global routing and track assignment (default false: Q-2019.12 has no detail-route counterpart).  R73 [M]: the
    # noise victims PrimeTime cannot fix (act_o feedthroughs dont_touch, u_acc U123/A2 650 um driver-to-load-cluster nets)
    # came out of a crosstalk-blind route.  (route_opt.flow.xtalk_reduction is deprecated in Q-2019.12, NDMUI-443, and
    # ran no crosstalk phase in r74 [M]: not set, R75.)
    foreach o {route.global.crosstalk_driven route.track.crosstalk_driven} { set_app_options -name $o -value true }
    # redundant vias (R71; Synopsys RM route settings): every detail route (route_auto, route_opt's ECO routing, route_eco)
    # ends with redundant via insertion at medium effort (single-cut vias -> 2-cut arrays where DRC-clean; no
    # add_via_mapping, the tool's default mapping).  R68 [M] without it: double-via rate 0.38 % (route.log).
    set_app_options -name route.common.post_detail_route_redundant_via_insertion -value medium
}
# feedthrough port nets (P(FEEDTHRU), dont_touch since init) routed with spacing multiplier P(FEEDTHRU_NDR) (R74; route.tcl
# before route_auto).  dont_touch keeps the cell and net out of optimisation (no buffering / sizing), not out of routing,
# so the router can still space them; PrimeTime cannot fix their noise (reason V), so it must not be routed in.
proc qb_feedthru_ndr {} {
    global P
    if {![info exists P(FEEDTHRU_NDR)]} return
    set n [get_nets -of_objects [get_ports $P(FEEDTHRU)]]
    create_routing_rule qb_feedthru -default_reference_rule -multiplier_spacing $P(FEEDTHRU_NDR)
    set_routing_rule $n -rule qb_feedthru
    qb_line "route feedthrough NDR qb_feedthru (spacing x $P(FEEDTHRU_NDR)) on [sizeof_collection $n] nets ($P(FEEDTHRU))"
}
# qb_fillers <step>: decaps (they carry M1) first and removed where they violate, then the metal-free FILL* close every
# remaining gap (R54 ran both in one create_stdcell_fillers: the removed DCAPs left empty gaps, Calibre NW.S.1 / OD2.S.5
# 27 004), then the poly density bound qb_po_dn <step> (R134) on the filled layout, from the poly area table qb_poly_table
# made for this step.
proc qb_fillers {step} {
    qb_poly_table $step
    qb_fill_cells $::QC_PNR_DCAP 1
    qb_fill_cells $::QC_PNR_FILL 0
    qb_po_dn $step
}
# qb_fill_cells <lib cells> <check>: create_stdcell_fillers of those cells in every empty site, PG connected; check 1:
# the ones that violate removed again
proc qb_fill_cells {lc chk} {
    set fl {}; foreach c $lc { lappend fl */$c }
    create_stdcell_fillers -lib_cells [get_lib_cells $fl]
    connect_pg_net -automatic
    if {$chk} { remove_stdcell_fillers_with_violation }
}
# Poly density bound of the fillers (R134).  Calibre PO.DN.1:H (drc deck: AREA(ALL_POLY) / AREA(CHIP) <= 0.40, ALL_POLY =
# drawn poly 17;0 OR dummy poly 17;1, CHIP = the layout extent) failed act a134 at 0.410864 [M]: DCAP* 33.03 points
# (DCAP64 alone 28.39), logic 5.94, FILL* 1.97, Calibre dummy poly 0.15.  The act logic covers 33.8 % of the rows and
# the fillers put a DCAP in every empty site first; the column (r134) is at 0.2513.  The sum over the placed instances
# of their master's ALL_POLY area equals Calibre's flat area of the cell layer exactly (R134 [M] a134 / r134: no poly
# overlap between instances), so the bound is computed, not estimated:
#   qb_poly_table <step>  the one producer of the per-master poly area table rpt/<step>_poly_area.txt: icc2/poly_area.py
#                         (klayout, QC_KL_PY) on the kit cell GDS QC_PNR_GDS, at run time on the build host, stamped
#                         with run dir, flow commit (common/act_chain.tcl qb_act_in_commit), step and the md5 of the
#                         cell GDS by its role (cell_gds, common/env.sh qb_kit_files); kit data stays in the run dir
#   qb_poly_read <step>   the table, gated: error when it is missing, malformed, or stale (a stamp other than this
#                         run dir / commit / step / the cell GDS's md5 now)
#   qb_po_density <areas> {<density> <master counts>}: sum over get_flat_cells -all (logic and physical-only cells) of
#                         master poly area / die area (qb_die_area); error for a master the table does not have
#   qb_po_dn <step>       above QB_PO_DN_MAX (common/limits.txt): DCAP instances removed and their sites refilled with
#                         FILL* (qb_fill_cells), most poly-dense DCAP master (poly / cell area) first, as many as the
#                         excess over the bound needs at the poly saved per swap (DCAP minus the FILL of its width), spread
#                         evenly over the master's instances in row order; recomputed, at most 4 rounds (a DCAP whose
#                         FILL has as much poly or more is never swapped: DCAP4 / FILL4).  At or below
#                         the bound nothing changes (no swap, the layout as the fillers left it).  R134 [M] replay of
#                         a134 label eco: 0.409143 -> 0.380000 by 8113 DCAP64 -> FILL64, route / LVS / PG / legality
#                         gates PASS, Calibre ALL_POLY / extent 0.381706 (PO.DN.1:H 0 results); column r134: 0.248547,
#                         0 swaps.  One summary line
#                         "QB_PO_DN <step> before <d> after <d> limit <l> die_um2 <a> swapped <n> (<master> <n> ...)
#                         fill_cells <n> -> <n>"; error (the pnr / eco step fails) when the table gate fails or the
#                         density after is above the bound.  The Calibre DRC gate is unchanged: the bound keeps the
#                         layout under the rule, Calibre still judges it.
proc qb_poly_table_file {step} { return $::R/rpt/${step}_poly_area.txt }
proc qb_poly_stamp {step} {
    list run [file normalize $::R] commit [qb_act_in_commit] step $step md5 [lindex [exec md5sum $::QC_PNR_GDS] 0]
}
proc qb_poly_table {step} {
    set f [qb_poly_table_file $step]
    file delete -- $f
    set s [qb_poly_stamp $step]
    exec env PYTHONPATH=$::env(QC_KL_PY) $::env(QC_PY) $::QBF/icc2/poly_area.py $::QC_PNR_GDS $f \
        [dict get $s run] [dict get $s commit] $step 2>@ stderr
    return $f
}
proc qb_poly_read {step} {
    set f [qb_poly_table_file $step]
    if {![file readable $f]} { error "QB_PO_DN $step: no poly area table rpt/[file tail $f] (qb_poly_table)" }
    set h [open $f]; set ls [split [string trimright [read $h] "\n"] "\n"]; close $h
    if {![regexp {^QB_POLY_AREA run (\S+) commit (\S+) step (\S+) kit cell_gds md5 ([0-9a-f]{32}) layer 17 cells (\d+)$} \
        [lindex $ls 0] -> r c s m n]} { error "QB_PO_DN $step: rpt/[file tail $f] header is not 'QB_POLY_AREA run .. commit .. step .. kit cell_gds md5 .. layer 17 cells <n>'" }
    set now [qb_poly_stamp $step]
    foreach {k v} [list run $r commit $c step $s md5 $m] {
        if {$v ne [dict get $now $k]} { error "QB_PO_DN $step: rpt/[file tail $f] stale: $k $v, now [dict get $now $k]" }
    }
    set a [dict create]
    foreach l [lrange $ls 1 end] {
        if {[llength $l] != 2 || ![string is double -strict [lindex $l 1]] || [lindex $l 1] < 0 || [dict exists $a [lindex $l 0]]} {
            error "QB_PO_DN $step: rpt/[file tail $f] line '$l' is not '<new cell> <area>'"
        }
        dict set a {*}$l
    }
    if {[dict size $a] != $n || $n == 0} { error "QB_PO_DN $step: rpt/[file tail $f] has [dict size $a] cells, header $n" }
    return $a
}
# die area (um2): the block boundary polygon (shoelace)
proc qb_die_area {} {
    set p [get_attribute [current_block] boundary]
    set s 0.0
    foreach a $p b [concat [lrange $p 1 end] [lrange $p 0 0]] { set s [expr {$s + [lindex $a 0] * [lindex $b 1] - [lindex $b 0] * [lindex $a 1]}] }
    return [expr {abs($s) / 2.0}]
}
proc qb_po_density {pa} {
    set cnt [dict create]
    foreach r [get_attribute -quiet [get_flat_cells -all -quiet] ref_name] { dict incr cnt $r }
    set s 0.0; set miss {}
    foreach m [lsort [dict keys $cnt]] {
        if {![dict exists $pa $m]} { lappend miss $m; continue }
        set s [expr {$s + [dict get $cnt $m] * [dict get $pa $m]}]
    }
    if {[llength $miss]} { error "QB_PO_DN: masters without a poly area in the table: [join $miss { }]" }
    return [list [expr {$s / [qb_die_area]}] $cnt]
}
proc qb_po_dn {step} {
    set lim [qb_limit QB_PO_DN_MAX]
    set pa [qb_poly_read $step]
    set A [qb_die_area]
    set nfill {{cnt} { set n 0; foreach m [concat $::QC_PNR_DCAP $::QC_PNR_FILL] { if {[dict exists $cnt $m]} { incr n [dict get $cnt $m] } }; return $n }}
    lassign [qb_po_density $pa] d0 cnt
    set f0 [apply $nfill $cnt]
    set d $d0; set sw [dict create]
    if {$d0 > $lim} {
        # DCAP masters by poly density (poly / cell area), each with the poly of the FILL of its width (0: none)
        set ms {}
        foreach m $::QC_PNR_DCAP {
            set lc [index_collection [get_lib_cells */$m] 0]
            set w [get_attribute $lc width]; set fp 0.0
            foreach x $::QC_PNR_FILL {
                if {abs([get_attribute [index_collection [get_lib_cells */$x] 0] width] - $w) < 1e-6} { set fp [dict get $pa $x] }
            }
            lappend ms [list $m [expr {[dict get $pa $m] / ($w * [get_attribute $lc height])}] [expr {[dict get $pa $m] - $fp}]]
        }
        set ms [lsort -real -decreasing -index 1 $ms]
        for {set k 0} {$d > $lim && $k < 4} {incr k} {
            set need [expr {($d - $lim) * $A}]; set rm {}
            foreach x $ms {
                lassign $x m - save
                if {$need <= 0} break
                if {$save <= 0} continue
                set cs [get_flat_cells -all -quiet -filter "ref_name==$m"]
                set N [sizeof_collection $cs]
                if {!$N} continue
                set n [expr {min($N, int(ceil($need / $save)))}]
                # spread evenly over the master's instances in row order (y, then x)
                set o [lsort -real -index 2 [lsort -real -index 1 [lmap c [get_object_name $cs] xy [get_attribute $cs origin] {
                    list $c {*}$xy }]]]
                for {set i 0} {$i < $n} {incr i} { lappend rm [lindex $o [expr {int(($i + 0.5) * $N / $n)}] 0] }
                dict incr sw $m $n
                set need [expr {$need - $n * $save}]
            }
            if {![llength $rm]} break
            remove_cells [get_flat_cells -all $rm]
            qb_fill_cells $::QC_PNR_FILL 0
            lassign [qb_po_density $pa] d cnt
        }
    }
    set n [expr {[dict size $sw] ? [tcl::mathop::+ {*}[dict values $sw]] : 0}]
    qb_line [format "QB_PO_DN %s before %.6f after %.6f limit %s die_um2 %.3f swapped %d (%s) fill_cells %d -> %d" $step $d0 $d $lim $A \
        $n [expr {$n ? $sw : "none"}] $f0 [apply $nfill $cnt]]
    if {$d > $lim} { error "QB_PO_DN $step: poly density [format %.6f $d] above QB_PO_DN_MAX $lim after $n DCAP -> FILL swaps" }
}
# Route closure + hard gate (R92, PI decision): route.tcl after the last route_opt, eco.tcl after route_eco, each after
# qb_fillers, i.e. on the layout that is written out.
# Why [M] (r91b, r92x): route_auto's first detail route ended with 0 violations; redundant-via insertion left 1024 and
# the detail route after it stopped at its iteration cap with 3 (Short / Same net spacing / Less than minimum edge
# length on M1, one net); both route_opt passes and route_eco stopped the same way ("reached max number of iterations",
# route_eco "not converging" after iteration 10).  A new route_detail on the stored DRCs cleared them in its first
# iteration, with the fillers in place as here (r92x x1: 3 -> 0 DRCs, 0 open nets, 305 s).
#   closure  check_routes; while DRCs / antenna violations remain and fewer than <passes> passes ran:
#            route_detail -incremental true -initial_drc_from_input true, check_routes.  One summary line per pass.
#            <passes> is the caller's: route.tcl QB_CLOSE_PASSES; eco.tcl 0 = gate only (R92 follow-up, PI decision: a
#            closure pass may run inside an ECO round only if it is local, and it is not.  [M] r91b label eco, scratch
#            copies, route geometry against the label with re-segmented wires merged: this pass 3 -> 0 DRCs in one
#            detail-route partition, yet 26 205 new / 49 223 removed geometry items on 25 792 nets (1 468 / 1 471 vias:
#            the redundant-via insertion after it); with -coordinates <the DRC boxes + 5 um> and that insertion off
#            3 -> 0 as well, 0 vias, but still 23 035 / 46 889 wire items (new: M2 11 682, M1 10 390) on 24 981
#            nets anywhere in the block: route_detail's own database update rewrites short wire shapes).  What
#            route_eco leaves in a round therefore fails the gate.
#   gate     check_routes: 0 DRCs, 0 open nets, 0 antenna violations; check_lvs -check_child_cells true: 0 shorts,
#            0 open nets, 0 floating routes.  Without -check_child_cells check_lvs does not compare the routes with the
#            shapes inside cells (man: default false): r91b label route [M] 0 shorts without it, 2 with it (net n1803 x
#            cell U2741 on M1, the short Calibre LVS found).  A count missing from a report (NA) fails the gate.
#            On failure the block is saved as label <step>_fail (the evidence; no step reads it) and the step errors,
#            without save_lib (R111 [M] scratch copy of x109one_a's library: save_block -as route_fail; save_lib also wrote
#            the modified in-memory block over label route on disk, route_fail alone left route as it was).
set ::QB_CLOSE_PASSES 3
# qb_rpt_counts <text> {key regexp ...}: the last match of each one-capture regexp in a report text, NA if none
proc qb_rpt_counts {t pats} {
    set r {}
    foreach {k re} $pats { set m [regexp -all -inline -- $re $t]; lappend r $k [expr {[llength $m] ? [lindex $m end] : "NA"}] }
    return $r
}
# qb_check_routes <step>: check_routes (it stores the DRCs route_detail -initial_drc_from_input reads) ->
# rpt/<step>_check_routes.rpt; returns {drc n open n antenna n types {<DRC type> <count> ...}}
proc qb_check_routes {step} {
    redirect -variable t { check_routes }
    set h [open $::R/rpt/${step}_check_routes.rpt w]; puts $h $t; close $h
    set c [qb_rpt_counts $t {drc {Total number of DRCs = (\d+)} open {Total number of open nets = (\d+)}
        antenna {Total number of antenna violations = (\d+)}}]
    set ty {}
    if {[regexp {DRC-SUMMARY:\n[^\n]*TOTAL VIOLATIONS[^\n]*\n((?:\t[^\n]+ : +\d+\n)*)} $t -> b]} {
        foreach l [split [string trim $b "\n"] "\n"] { if {[regexp {^\t(.+?) : +(\d+)$} $l -> n v]} { lappend ty "$n $v" } }
    }
    return [dict set c types [join $ty {, }]]
}
proc qb_route_close {step {passes {}}} {
    global P
    if {$passes eq ""} { set passes $::QB_CLOSE_PASSES }
    set cnt {{c} { set t [dict get $c types]; return "[dict remove $c types][expr {$t eq "" ? "" : " ($t)"}]" }}
    set num {{c} { dict remove $c types }}
    # DRCs + antenna violations left for the detail router; 0 when a count is unreadable (the gate then fails on the NA)
    set todo {{c} { expr {[string is integer -strict [dict get $c drc]] && [string is integer -strict [dict get $c antenna]]
        ? [dict get $c drc] + [dict get $c antenna] : 0} }}
    set c [qb_check_routes $step]
    qb_line "$step close pass 0: check_routes [apply $cnt $c]"
    for {set k 0} {$k < $passes && [apply $todo $c] > 0} {} {
        incr k; set t0 [clock seconds]
        route_detail -incremental true -initial_drc_from_input true
        set c [qb_check_routes $step]
        qb_line "$step close pass $k: route_detail -incremental true -initial_drc_from_input true -> check_routes [apply $cnt $c], [expr {[clock seconds] - $t0}] s"
    }
    redirect -variable t { check_lvs -check_child_cells true -max_errors 0 }
    set h [open $::R/rpt/${step}_check_lvs.rpt w]; puts $h $t; close $h
    set l [qb_rpt_counts $t {short {Total number of short violations is (\d+)} open {Total number of open nets is (\d+)}
        floating {Total number of floating route violations is (\d+)}}]
    set bad {}
    foreach {n d} [list check_routes [apply $num $c] check_lvs $l] { dict for {key v} $d { if {$v ne "0"} { lappend bad "$n $key $v" } } }
    qb_line "$step gate: check_routes [apply $num $c]; check_lvs -check_child_cells true $l; $k closure pass(es): [expr {[llength $bad] ? "FAIL ([join $bad {, }])" : "PASS"}]"
    if {[llength $bad]} {
        save_block -as $P(TOP)/${step}_fail
        error "$step: route gate failed ([join $bad {, }]); block saved as label ${step}_fail (rpt/${step}_check_routes.rpt, rpt/${step}_check_lvs.rpt)"
    }
}
# Netlist-targeted hold-cell reservation (R87, PI decision; place.tcl before place_opt, enabled per block by
# P(HOLD_RESERVE) = the input-port globs, column: pw / pf / w_ld).
# Why [M] (R80-R86): the direct port -> AO22 -> flop paths of the pin-adjacent register banks each need about one hold
# cell; r84 left 37 PT-unfixable (reason D) hold endpoints pw / w_ld -> u_pbw in a 100 %-full window (R86, exact bbox
# overlap: flops 45 %, AO22 26 %, ICC2 hold cells 27 %; block 0.62).  The R85 bbox-region density cap was not targeted
# (45 % of the core, setup -0.21) and is removed.
# What: every leaf cell driven directly by one of those ports whose fanout reaches a register within 2 cell levels
# (the cell is a register, or it drives a register input) gets a SOFT outer keepout margin, on its right side only, of
# the width of the narrowest cell of the shared hold-cell list (common/lib_cells.tcl qb_hold_cells; width from the
# library, nothing hard-coded).  Soft: only the coarse placer keeps out, optimisation and legalisation (the later hold
# cells) may use the sites, so the reservation holds exactly one hold cell next to each cell that needs one.
proc qb_hold_reserve {} {
    global P
    if {![info exists P(HOLD_RESERVE)]} return
    lassign [qb_lib_cell_min [qb_hold_cells]] wd ht hc
    lassign [qb_hold_reserve_cells $P(HOLD_RESERVE)] cs np nreg ncmb
    create_keepout_margin -type soft -outer [list 0 0 $wd 0] $cs
    foreach_in_collection c $cs { incr rc([get_attribute $c ref_name]) }
    set rl {}; foreach k [lsort [array names rc]] { lappend rl $k:$rc($k) }
    lassign [get_attribute [get_core_area] bbox] c0 c1
    set ca [expr {([lindex $c1 0] - [lindex $c0 0]) * ([lindex $c1 1] - [lindex $c0 1])}]
    set a [expr {[sizeof_collection $cs] * $wd * $ht}]
    qb_line [format "hold_reserve ports %d cells %d (register %d, combinational -> register %d) refs %s keepout soft right %.3f um (%s) area %.1f um2 (%.3f %% of core)" \
        $np [sizeof_collection $cs] $nreg $ncmb $rl $wd $hc $a [expr {100.0 * $a / $ca}]]
}
# narrowest cell of a lib-cell name list (common/lib_cells.tcl qb_hold_cells, qb_data_buffers): {width height name} from the library
proc qb_lib_cell_min {cells} {
    set wl {}
    foreach c $cells { foreach_in_collection l [get_lib_cells */$c] { lappend wl [list [get_attribute $l width] [get_attribute $l height] $c] } }
    return [lindex [lsort -real -index 0 $wl] 0]
}
# Input-port isolation (R88, PI decision; standard hierarchical practice): every input port of P(ISOLATE) (globs; column:
# every non-clock input but act, whose net carries the sized dont_touch act -> act_o feedthrough and its budget) gets one
# buffer at its pin, so every internal net has a cell driver that ICC2 / PrimeTime can size, buffer and noise-fix, and the
# port net is a short stub.  Why [M]: r87 PT noise on the unbuffered 1003 um port net s_rd[487] was
# unfixable, the driver being a port.  How: ICC2's own set_isolate_ports before place_opt (place.tcl), which inserts the
# buffers; driver = the narrowest data buffer of the library minus QC_DONT_USE (common/lib_cells.tcl qb_data_buffers),
# i.e. the least load on the external driver, without -force so optimisation sizes it like any internal cell.  The IO
# budget is untouched: the driving cell / transition and the input delays model the external driver at the port, the
# isolation buffer is internal logic.  A port whose net has no leaf load fails (R114; hunt round 15 on f8f6eee: it was
# counted "unloaded" and passed, so a P(ISOLATE) glob that lost its loads went unseen) unless P(ISOLATE_UNLOADED)
# (optional globs, each matching P(ISOLATE) ports) declares it: qb_isolate_unloaded; [M] col r100 .. r102 and rgr
# rgd625742a: unloaded 0, so neither block declares any.
proc qb_isolate_unloaded {ports} {   # the unloaded ports of <ports> that P(ISOLATE_UNLOADED) does not declare, as names
    global P
    set decl {}
    if {[info exists P(ISOLATE_UNLOADED)]} {
        set decl [get_ports -quiet $P(ISOLATE_UNLOADED)]
        set out [remove_from_collection $decl $ports]
        if {![sizeof_collection $decl] || [sizeof_collection $out]} { error "qb_isolate: P(ISOLATE_UNLOADED) $P(ISOLATE_UNLOADED) matches [sizeof_collection $decl] ports, [sizeof_collection $out] of them not in P(ISOLATE)" }
    }
    set bad {}
    foreach_in_collection p $ports {
        if {[sizeof_collection [get_pins -quiet -leaf -of_objects [get_nets -quiet -of_objects $p] -filter "direction==in"]]} continue
        if {[sizeof_collection $decl] && [sizeof_collection [remove_from_collection -intersect $decl $p]]} continue
        lappend bad [get_object_name $p]
    }
    return $bad
}
proc qb_isolate_port_set {} {
    global P
    set ports [get_ports $P(ISOLATE) -filter "direction==in"]
    if {![sizeof_collection $ports]} { error "qb_isolate_ports: no input port matches $P(ISOLATE)" }
    return [qb_isolate_can $ports P(ISOLATE)]
}
# <ports> if set_isolate_ports can isolate each of them: an error naming <what> on a clock source or a dont_touch port
# net, which it skips without a message (man set_isolate_ports)
proc qb_isolate_can {ports what} {
    set cs [get_attribute -quiet [get_clocks -quiet] sources]
    if {[sizeof_collection $cs]} {
        set ck [remove_from_collection -intersect $ports $cs]
        if {[sizeof_collection $ck]} { error "qb_isolate_ports: $what matches clock source [get_object_name $ck]" }
    }
    set dt [filter_collection [get_nets -quiet -of_objects $ports] "dont_touch==true"]
    if {[sizeof_collection $dt]} { error "qb_isolate_ports: $what: [sizeof_collection $dt] dont_touch port nets, e.g. [get_object_name [index_collection $dt 0]]" }
    return $ports
}
# Output-port isolation (R137): every output port whose net also loads an internal pin gets one buffer between its driver
# and the port, so the port net is buffer -> port only.  Why [M] act a136: the act registers its own output ports (RTL
# qb_act2.sv dsc1 <= {d_vld, d_ctx, d_first, ...}), so 22 d_* port nets also loaded a flop D pin; extract_model warned
# MEXT-75 (port connected with both input and output pins), which blk_etm_warnings fails, and the ETM pin capacitance
# included that D pin (d_first 0.009783 vs the netlist reference's port net wire 0.008576 pF; etmcheck capacitance).  The
# set is the netlist's (no list in a block config), isolated as the inputs (qb_isolate_ports: same driver, same ICC2
# command, magnet); a block without such a port (column, rgr) is unchanged.  qb_isolate_report fails any such port net
# at place, route and every ECO label.
proc qb_names {c} { expr {[sizeof_collection $c] ? [get_object_name $c] : {}} }   ;# names of a collection, {} if empty
proc qb_isolate_out_set {} {   # the output ports whose net has a leaf input pin (an internal load)
    set out {}
    foreach_in_collection p [get_ports -quiet -filter "direction==out"] {
        if {[sizeof_collection [get_pins -quiet -leaf -of_objects [get_nets -quiet -of_objects $p] -filter "direction==in"]]} { set out [add_to_collection $out $p] }
    }
    return $out
}
# port-name families of a port collection with their counts (log lines)
proc qb_port_families {ports} {
    foreach n [get_object_name $ports] { incr f([regsub {\[\d+\]$} $n {}]) }
    return [join [lmap k [lsort [array names f]] { string cat $k : $f($k) }]]
}
# set_isolate_ports on <ports> (driver: the narrowest data buffer, above) and its read-back; returns the driver's log text
proc qb_isolate_set {ports} {
    lassign [qb_lib_cell_min [qb_data_buffers]] wd ht bc
    set cap [get_attribute -quiet [index_collection [get_lib_pins -quiet -of_objects [index_collection [get_lib_cells */$bc] 0] -filter "direction==in"] 0] capacitance]
    # (-driver excludes -type, a buffer being the default; Q-2019.12 errors on both and goes on: R88 [M])
    set_isolate_ports -driver $bc $ports
    redirect -variable ri { report_isolate_ports $ports }
    if {![regexp {(\d+) of (\d+) ports are isolate_ports} $ri -> a b] || $a != [sizeof_collection $ports]} { error "qb_isolate_ports: report_isolate_ports [string range $ri end-200 end]" }
    return [format "driver %s (%.3f x %.3f um, I cap %s pF; narrowest of %s)" $bc $wd $ht $cap [join [qb_data_buffers] /]]
}
# the loaded input ports of P(ISOLATE) and the output ports of qb_isolate_out_set (their names in ::QB_ISOLATE_OUT for
# qb_isolate_magnet / qb_isolate_report of the place session); 1 if any port is isolated
proc qb_isolate_ports {} {
    global P
    set any 0
    if {[info exists P(ISOLATE)]} {
        set ports {}; set nu 0; set all [qb_isolate_port_set]
        set ud [qb_isolate_unloaded $all]
        if {[llength $ud]} { error "qb_isolate_ports: [llength $ud] P(ISOLATE) ports without a load, not declared in P(ISOLATE_UNLOADED): [lrange $ud 0 4]" }
        foreach_in_collection p $all {
            if {[sizeof_collection [get_pins -quiet -leaf -of_objects [get_nets -quiet -of_objects $p] -filter "direction==in"]]} { lappend ports $p } else { incr nu }
        }
        set ports [get_ports $ports]
        set drv [qb_isolate_set $ports]
        set rest [remove_from_collection [get_ports -filter "direction==in"] $ports]
        qb_line [format "isolate ports %d (%s) unloaded %d %s inputs not isolated %d (%s)" \
            [sizeof_collection $ports] [qb_port_families $ports] $nu $drv [sizeof_collection $rest] [qb_port_families $rest]]
        set any 1
    }
    set out [qb_isolate_out_set]; set ::QB_ISOLATE_OUT [qb_names $out]
    set no [sizeof_collection [get_ports -quiet -filter "direction==out"]]
    if {[sizeof_collection $out]} {
        set drv [qb_isolate_set [qb_isolate_can $out "output ports with an internal load"]]
        qb_line [format "isolate outputs %d of %d with an internal load (%s) %s" [sizeof_collection $out] $no [qb_port_families $out] $drv]
        set any 1
    } else { qb_line "isolate outputs 0 of $no with an internal load" }
    return $any
}
# isolation buffers to their pins (place.tcl, between place_opt -to initial_drc, which inserts them, and -from initial_opto):
# ICC2 places them by wire length, not at the pin (R88 [M] r88 first place: port -> buffer Manhattan p50 44.6, max 430.9 um,
# 141 s_rd stubs > 200 um, i.e. still long port-driven nets).  ICC2's magnet_placement pulls each port's buffer (-cells:
# an input port's one load; R137, an isolated output port's driver, its net having no internal load) next to the port
# terminal and marks it legalize_only, so later placement leaves it there while optimisation may still size it.
proc qb_isolate_magnet {} {
    global P
    set ports {}; set bufs {}
    set iso ""
    if {[info exists P(ISOLATE)]} { set iso [qb_isolate_port_set] }
    if {[llength $::QB_ISOLATE_OUT]} { set iso [add_to_collection $iso [get_ports $::QB_ISOLATE_OUT]] }
    foreach_in_collection p $iso {
        set n [get_nets -quiet -of_objects $p]; set dir [get_attribute $p direction]
        set ld [get_pins -quiet -leaf -of_objects $n -filter "direction==$dir"]
        if {[sizeof_collection $ld] == 1 && ($dir eq "in" || ![sizeof_collection [get_pins -quiet -leaf -of_objects $n -filter "direction==in"]])} {
            lappend ports $p; lappend bufs [get_cells -of_objects $ld]
        }
    }
    set n [sizeof_collection [magnet_placement -cells [get_cells $bufs] -mark_legalize_only -get_collection [get_ports $ports]]]
    qb_line "place isolate magnet ports [llength $ports] cells pulled $n legalize_only"
}
# isolation gate + metrics (place.tcl, route.tcl, eco.tcl): no output port net has an internal load (every block, R137;
# logged with the driver refs of the outputs this session isolated, i.e. at place); every loaded P(ISOLATE) port net has
# exactly one leaf load, a one-input buffer cell: a data buffer, a CKBD<n> (optimisation re-sizes through the clock
# buffers) or a hold cell, which hold fixing puts on the stub in front of the isolation buffer (R88 [M] r88 route: 216
# ports, e.g. pf[640] -> DEL005); error otherwise.  Port-loading cells, their area (all kinds), the stub as Manhattan
# port-to-load-pin distance and routed wire
proc qb_isolate_report {step} {
    global P
    set lo [qb_isolate_out_set]; set dr ""
    if {[info exists ::QB_ISOLATE_OUT] && [llength $::QB_ISOLATE_OUT]} {
        foreach_in_collection p [get_ports $::QB_ISOLATE_OUT] {
            incr dc([get_attribute [get_cells -of_objects [get_pins -leaf -of_objects [get_nets -of_objects $p] -filter "direction==out"]] ref_name])
        }
        set dr " isolated [llength $::QB_ISOLATE_OUT] driver refs [join [lmap k [lsort [array names dc]] { string cat $k : $dc($k) }]]"
    }
    qb_line [format "%s isolate outputs with an internal load %d of %d %s%s" $step [sizeof_collection $lo] \
        [sizeof_collection [get_ports -quiet -filter "direction==out"]] [lrange [qb_names $lo] 0 4] $dr]
    if {[sizeof_collection $lo]} { error "qb_isolate_report $step: [sizeof_collection $lo] output port nets with an internal load, e.g. [lrange [qb_names $lo] 0 4]" }
    if {![info exists P(ISOLATE)]} return
    set ok [lsort -unique [concat [qb_data_buffers] [qb_hold_cells]]]
    set ni 0; set nu 0; set bad {}; set area 0.0; set mm {0 -}; set mr {0 -}; set all [qb_isolate_port_set]
    set ud [qb_isolate_unloaded $all]
    foreach_in_collection p $all {
        set n [get_nets -quiet -of_objects $p]
        set ld [get_pins -quiet -leaf -of_objects $n -filter "direction==in"]
        if {![sizeof_collection $ld]} { incr nu; continue }
        set c [get_cells -of_objects $ld]; set r [get_attribute $c ref_name]
        if {[sizeof_collection $ld] != 1 || ([lsearch -exact $ok $r] < 0 && ![regexp {^CKBD\d+$} $r])} { lappend bad "[get_object_name $p]:[sizeof_collection $ld]:$r"; continue }
        incr ni; incr rc($r); set area [expr {$area + [get_attribute $c area]}]
        lassign [get_attribute [get_terminals -of_objects $p] bbox] a b
        lassign [get_attribute $ld bbox] e f
        set d [expr {abs(([lindex $a 0]+[lindex $b 0]-[lindex $e 0]-[lindex $f 0])/2.0) + abs(([lindex $a 1]+[lindex $b 1]-[lindex $e 1]-[lindex $f 1])/2.0)}]
        if {$d > [lindex $mm 0]} { set mm [list $d [get_object_name $p]] }
        set w 0.0
        foreach_in_collection s [get_shapes -quiet -of_objects $n -filter "shape_use==detail_route"] {
            lassign [get_attribute $s bbox] e f; set w [expr {$w + max([lindex $f 0]-[lindex $e 0], [lindex $f 1]-[lindex $e 1])}]
        }
        if {$w > [lindex $mr 0]} { set mr [list $w [get_object_name $p]] }
    }
    lassign [get_attribute [get_core_area] bbox] c0 c1
    set ca [expr {([lindex $c1 0] - [lindex $c0 0]) * ([lindex $c1 1] - [lindex $c0 1])}]
    qb_line [format "%s isolate port loads %d refs %s area %.1f um2 (%.3f %% of core) stub max manhattan %.1f um (%s) routed %.1f um (%s) unloaded %d not_isolated %d %s" \
        $step $ni [join [lmap k [lsort [array names rc]] { string cat $k : $rc($k) }]] $area [expr {100.0 * $area / $ca}] \
        {*}$mm {*}$mr $nu [llength $bad] [lrange $bad 0 4]]
    if {[llength $bad]} { error "qb_isolate_report $step: [llength $bad] P(ISOLATE) ports not isolated, e.g. [lrange $bad 0 4]" }
    if {[llength $ud]} { error "qb_isolate_report $step: [llength $ud] P(ISOLATE) ports without a load, not declared in P(ISOLATE_UNLOADED): [lrange $ud 0 4]" }
}
# Logical hierarchy flattened at init (R91, PI decision on R89 / R90; init.tcl right after link_block, before any
# constraint or optimisation): ICC2 ungroup_cells -all -flatten.  Why [M]: ICC2 add_buffer_on_route builds a buffer in the
# lowest common hierarchy of the loads it drives and PrimeTime names it in its own (r88: PT's U_PTECO_DRC_BUF15 inside
# u_shd drives U435/I1 and u_shd/U24/A2, ICC2's in u_core drives U435/I1 only), so the netlist ICC2 signs off was not the one
# PT timed.  With one flat level ICC2, PrimeTime (which reads ICC2's netlist) and LVS see the same names and add_buffer_on_route
# has only the top to build in.  ungroup keeps each cell's path as its flat name (u_core/u_pbw/U10, escaped in Verilog),
# so every name and glob of the flow is unchanged (R91 [M] r88 init label: 727 hierarchical -> 0, 220777 leaf cells kept).
# Gate: no hierarchical cell left, leaf-cell count unchanged.
proc qb_flatten {} {
    set nh [sizeof_collection [get_cells -quiet -hierarchical -filter "is_hierarchical==true"]]
    set nl [sizeof_collection [get_cells -quiet -hierarchical -filter "is_hierarchical==false"]]
    ungroup_cells -all -flatten
    set rh [sizeof_collection [get_cells -quiet -hierarchical -filter "is_hierarchical==true"]]
    set rl [sizeof_collection [get_cells -quiet -filter "is_hierarchical==false"]]
    qb_line "init flatten hierarchical cells $nh -> $rh, leaf cells $nl -> $rl (top level)"
    if {$rh || $rl != $nl} { error "qb_flatten: $rh hierarchical cells left, leaf cells $nl -> $rl" }
}
# PT change-list gate (R89; R91 flat), eco.tcl right after sourcing the list, before placement / routing.  It reads the list
# as PT wrote it (common/eco_changes.tcl; nothing is rewritten) and checks, in the block: every named cell (size_cell,
# get_cells, -new_cell_names, add_buffer_on_route buffers), net (-new_net_names), pin (get_pins, get_net -of) and port
# exists (an insert_buffer on several pins / ports: each of them, R119); size_cell / insert_buffer / add_buffer_on_route lib cells = the cell's ref; and every new cell of the list against
# PT's new-cell record (qb_eco_cells_file, signoff/pt/drv_eco.tcl): one record per new cell, the ICC2 cell of that name with
# PT's lib cell and exactly PT's load pins (R90 [M]: a name match alone missed a buffer driving 1 of PT's 2 loads).  A line
# of no known form is counted as unparsed.  The driver of an add_buffer_on_route net is a pin or an input port
# (qb_eco_driver, as qb_eco_route_tree; R106: before, a pin only, so a port-driven line failed here as a missing pin).
# Writes rpt/eco_names.rpt; returns {summary line, number of failures}.
proc qb_eco_names {chg} {
    current_instance
    set rec [dict create]; set nrec -1; set rf [qb_eco_cells_file $chg]
    if {[file exists $rf]} {
        set fh [open $rf]; set nrec 0
        foreach l [split [read $fh] "\n"] { if {$l ne ""} { incr nrec; dict lappend rec [lindex $l 0] [lrange $l 1 2] } }
        close $fh
    }
    set sc ""; set bad {}; set nu 0
    foreach k {cell net pin port drv abor ref} { set n($k) 0; set m($k) 0 }
    foreach l [qb_eco_lines $chg] {
        lassign [qb_eco_parse $l $sc] k f
        set want {}
        switch $k {
            scope    { set sc [lindex $f 0]; continue }
            size     { lassign $f c r; lappend want cell $c ref [list $c $r] }
            loc      { lappend want cell [lindex $f 0] }
            ins      { lassign $f ty o r nn c; lappend want $ty $o net $nn cell $c ref [list $c $r] }
            abor     { lappend want drv [lindex $f 0]; foreach {c r} [lrange $f 1 end] { lappend want abor $c ref [list $c $r] } }
            unparsed { incr nu; lappend bad "unparsed: $l"; continue }
        }
        foreach {k o} $want {
            incr n($k)
            switch $k {
                cell - abor { set ok [sizeof_collection [get_cells -quiet $o]] }
                net  { set ok [sizeof_collection [get_nets -quiet $o]] }
                pin - port {
                    # every pin / port of the list (insert_buffer on several loads names them all, R119; round-19 finding:
                    # the collection of the whole list passed when any one of them existed)
                    set miss [lmap x $o { if {[sizeof_collection [get_${k}s -quiet $x]]} continue; set x }]
                    set ok [expr {[llength $o] && ![llength $miss]}]
                    if {[llength $miss]} { set o "$miss (of {$o})" }
                }
                drv  { set ok [sizeof_collection [qb_eco_driver $o]] }
                ref  { lassign $o c r; set ok [expr {[get_attribute -quiet [get_cells -quiet $c] ref_name] eq $r}] }
            }
            if {!$ok} { incr m($k); lappend bad "$k missing/mismatch: $o" }
        }
    }
    # every new cell of the list: exactly one PT record; the ICC2 cell of that name has PT's lib cell and load pins
    set nn 0; set nm 0; set nr 0; set nld 0
    foreach x [qb_eco_new_cells $chg] {
        lassign $x c r; incr nn
        if {$nrec < 0 || ![dict exists $rec $c] || [llength [dict get $rec $c]] != 1} { incr nr; lappend bad "new: no single PT record: $c"; continue }
        lassign [lindex [dict get $rec $c] 0] pr pl
        set ic [get_cells -quiet $c]
        if {![sizeof_collection $ic]} { incr nm; lappend bad "new missing: $c"; continue }
        if {[get_attribute $ic ref_name] ne $pr} { incr nr; lappend bad "new lib cell: $c ICC2 [get_attribute $ic ref_name] PT $pr" }
        set il [qb_eco_loads $ic]
        if {$il ne [lsort -unique $pl]} { incr nld; lappend bad "new loads: $c ICC2 {$il} PT {$pl}" }
    }
    if {$nrec >= 0 && $nrec != $nn} { incr nr; lappend bad "new: PT record $nrec cells, change list $nn new cells" }
    redirect $::R/rpt/eco_names.rpt { puts [join $bad "\n"] }
    set t "eco names [file tail $chg]: cells $n(cell) missing $m(cell)"
    foreach {k w} {net nets pin pins port ports drv abor_drivers abor abor_buffers ref lib_cells} { append t " $w $n($k) missing $m($k)" }
    append t " new_cells $nn missing $nm load_mismatch $nld record_mismatch $nr unparsed $nu"
    return [list $t [expr {$m(cell) + $m(net) + $m(pin) + $m(port) + $m(drv) + $m(abor) + $m(ref) + $nm + $nld + $nr + $nu}]]
}
# The driver of an add_buffer_on_route net as the change list names it: the pin of that name, else the input port
proc qb_eco_driver {name} {
    set d [get_pins -quiet $name]
    if {[sizeof_collection $d]} { return $d }
    return [get_ports -quiet -filter "direction==in" $name]
}
# ECO route nets (R105, eco.tcl route_eco -nets): the cells the change list touches (size_cell, set_cell_location, new
# cells of insert_buffer / add_buffer_on_route) and the nets on their pins but PG.  Returns {cells nets}: the number of
# those cells and the net collection; error if the list has a change and touches no cell on a signal net (route_eco
# -nets would route nothing); an empty list (no change command, R116: a round with only spacing-rule nets) gives {0 {}}.
proc qb_eco_nets {chg} {
    current_instance
    set sc ""; set c {}
    foreach l [qb_eco_lines $chg] {
        lassign [qb_eco_parse $l $sc] k f
        switch $k {
            scope       { set sc [lindex $f 0] }
            size - loc  { lappend c [lindex $f 0] }
        }
    }
    foreach x [qb_eco_new_cells $chg] { lappend c [lindex $x 0] }
    set c [get_cells -quiet [lsort -unique $c]]
    set n [get_nets -quiet -of_objects [get_pins -quiet -of_objects $c] -filter "net_type!=power && net_type!=ground"]
    if {![sizeof_collection $n] && [qb_eco_change_count $chg]} { error "qb_eco_nets: [file tail $chg] touches no cell on a signal net" }
    return [list [sizeof_collection $c] $n]
}
# Spacing rule on noise victims (R116, PI decision; eco.tcl): the nets of <lst> (PrimeTime's pt_eco_ndr.txt, one net
# per line: the victims its last noise pass could not fix, signoff/pt/drv_eco.tcl qb_eco_ndr_nets, with the [M] case)
# get the routing rule qb_noise (spacing x 2, the form of qb_feedthru / qb_clk; created once in the design library) and
# lose their routes, so route_eco -nets routes them again under it.  A clock net or a net that already has a routing rule
# (a second rule would replace theirs) in the list is an error (R117; before, they were excluded here, and a list of only
# them ended the round as "nothing to route"): PrimeTime lists only the nets it finds eligible and records the others as
# unfixable (signoff/pt/drv_eco.tcl qb_eco_ndr_exclusion), so a net here that is not eligible is a disagreement of the two
# halves.  The nets ruled -> <rec> (one per line: common/block.sh blk_eco ends the loop when one is a victim again); a
# listed net missing in the block is an error.  Returns the nets ruled.
proc qb_eco_noise_ndr {lst rec lab} {
    current_instance
    set names {}
    if {[file exists $lst]} { set f [open $lst]; foreach l [split [read $f] "\n"] { if {[string trim $l] ne ""} { lappend names [string trim $l] } }; close $f }
    set all [get_nets -quiet -exact $names]
    if {[sizeof_collection $all] != [llength $names]} { error "qb_eco_noise_ndr: [sizeof_collection $all] of [llength $names] nets of [file tail $lst] in the block" }
    set clk [filter_collection $all "net_type==clock"]
    # (routing_rule "default" on every net without one, [M] r102 eco2: 239040 signal nets; qb_clk 512, qb_feedthru 4608)
    set own [filter_collection [remove_from_collection $all $clk] "routing_rule!=default"]
    if {[sizeof_collection $clk] || [sizeof_collection $own]} {
        error "qb_eco_noise_ndr: [file tail $lst] lists nets ICC2 cannot rule (PrimeTime's qb_eco_ndr_exclusion disagrees): clock [sizeof_collection $clk] [lrange [get_object_name $clk] 0 4], own rule [sizeof_collection $own] [lrange [get_object_name $own] 0 4]"
    }
    set n $all
    if {[sizeof_collection $n]} {
        if {![sizeof_collection [get_routing_rules -quiet qb_noise]]} { create_routing_rule qb_noise -default_reference_rule -multiplier_spacing 2 }
        set_routing_rule $n -rule qb_noise
        remove_routes -nets $n -global_route -detail_route
    }
    set f [open $rec w]; foreach x [get_object_name $n] { puts $f $x }; close $f
    qb_line "$lab noise NDR qb_noise (spacing x 2) on [sizeof_collection $n] of [llength $names] nets"
    return $n
}
# add_buffer_on_route points (eco.tcl): the change list as eco.tcl sources it.  PT writes each buffer {name lib_cell x y
# layer}; ICC2 takes only that point and gives the buffer the loads of the route subtree downstream of it.  Two ways the
# point alone does not reproduce what PT timed:
# * layer 0 (R95).  PT's (x, y) is the perpendicular projection of the new cell's centre onto the nearest wire of the net
#   and the layer that wire's, but r94 [M]: 3 of 99 have layer 0 and (x, y) the cell centre, off the route (change-list
#   lines 36, 52, 76).  ICC2 then detects the nearest wire itself; at line 36 an M6 and an M5 wire are equally near (1.450
#   um edge distance): UIED-333 "Can not find unique layer", UIED-309 / UIED-180, Tcl error, eco step stopped.  Replay [M]
#   (copy of r94): lines 36 / 52 / 76 -> M5 (tie with M6) / M3 / M2 (ICC2's own picks for 52 / 76), 0 errors.  Rule: (x, y)
#   projected onto the nearest centre line of the net's routed wires (path shapes) and that wire's layer; exact ties
#   (database units) to the lower LEF routing layer, then the lower x, y.
# * the load split (R101).  r98 round 1 [M] (51 lines): on 28 the point lies on a branch just below a route junction J
#   that has other load branches; on 26 of them PT's recorded load set is the subtree at the point, on 2 (BUF24, BUF49)
#   the whole subtree below J, so ICC2 gave those buffers fewer loads than PT timed and the change-list gate (qb_eco_names
#   load_mismatch 2) stopped the ECO.  Replays on a copy [M]: the point on the route edge just upstream of J reproduces
#   PT's set exactly (BUF49 (287.6, 210.4) M3: 6 / 6; BUF24 (287.7, 990.0) M2: 14 / 14); a point exactly on J does not
#   (the same subset, or UIED-159 "dangling route").  A geometric route-tree model (shape overlap, cut at the point)
#   reproduced ICC2's load set on all 51 lines: qb_eco_route_tree / qb_eco_route_cut below.  Rule: where the model's load
#   set at PT's point differs from PT's new-cell record (qb_eco_cells_file), the point moves to the middle of the route
#   edge whose downstream subtree is exactly PT's set (nearest to PT's point; ties to the lower LEF layer, x, y); if no edge
#   isolates that set, error: the list cannot be applied as PT timed it (the gate stays).
# * several buffers on one net (R112).  r101 round 1 [M]: line 54 has two buffers on one net (-user_specified_buffers
#   {U_PTECO_DRC_BUF24 ... U_PTECO_DRC_BUF42 ...}); the resolver checked a buffer of a one-buffer line only, on the
#   original tree, and ICC2 gave BUF24 the subtree at its point, BUF42's input and U166/B1 with it, where PT timed U160/B1
#   alone (qb_eco_names load_mismatch 1).  PT writes both forms: several buffers on one line, and one line per buffer
#   naming the net by its original driver pin each time (r87 HOLD_BUF16 / 19, r88 DRC_BUF1 / 5).  Rule: the buffers of the
#   list are resolved one by one in change-list order on one tree model per net; each inserted buffer splits the model
#   as ICC2 does (qb_eco_route_split: its input a load on the driver side, its output the source of the downstream part).
#   A buffer is resolved on the net its line names: the driver's net as the earlier buffers left it, or the net of a new
#   buffer's output pin named as the driver; a line of several buffers on the whole route of that net as it was at the
#   line (ICC2 cuts it at every point of the line).  Its load set to reproduce is PT's record with the input pin of every
#   new buffer of the list not yet inserted replaced by that buffer's record (it sits below the point until inserted).
#   Where no route edge isolates that set (r101 BUF24 [M]: U160/B1 hangs on a via stack at the junction of the M3 wires
#   to BUF42's 22 loads, so no wire edge has U160/B1 alone downstream), the buffer is applied as insert_buffer on exactly
#   PT's load pins instead (PI decision): same lib cell and cell name, PT's set_cell_location of it re-applied, written
#   after its add_buffer_on_route line (whose other buffers cut the route intact), logged and counted as a fallback;
#   the model takes those loads off the route as the buffer's input (qb_eco_route_rewire).  Error, not fallback, for an
#   inconsistent record: a load pin in two new cells' records, PT's loads not all on one net of the line's route, or a
#   record that drives a buffer of its own line not inserted yet (R128: one of a later line takes its loads from the
#   fallback's output, below).  The fallback's objects are pins or ports (qb_eco_objects, R128: PT's records hold output
#   ports, which get_pins alone dropped).
# * the follow-on move (R108).  PT writes a set_cell_location after most add_buffer_on_route lines, which moves the new
#   buffer off its route point (rgr rg039bd31a [M]: U_PTECO_SETUP_BUF4 2.6 um).  PT times the buffer as the original
#   route split at the point; route_eco instead rerouted both new nets to the moved cell at 1.97x PT's estimated
#   capacitance, -25 to -30 ps on its paths, the worst implementation error of the measured rounds.  Rule: that
#   set_cell_location is not applied, the buffer stays at its (resolved) route point; place_eco_cells -legalize_only may
#   still nudge it to a legal site (eco.tcl reports the displacement, qb_eco_abor_report).  Replay [M] (copy of
#   rg039bd31a, round-1 list): BUF4 legalised 0.4 um from its point, its 13 y2_reg paths -30 -> -25 ps against PT; the
#   rest is PT's split estimate itself (output net 10.2 fF routed, PT 5.2; both new nets 33.8 um vs the 29.6-um route).
# * PrimeTime's insert_buffer lines (R128).  The model followed the add_buffer_on_route buffers only, on the pre-ECO
#   route, so a buffer whose PT record names an insert_buffer cell's pin could not be matched, and an insert_buffer listed
#   before a line on the same net changed a net the model did not.  ICC2 [M] (copy of rgr rg521e20ea, route label):
#   insert_buffer on a driver pin D moves D's route to the new buffer's output (D's net: no shape, the buffer's input
#   its only load); add_buffer_on_route on D's net then fails (UIED-341), on the buffer output's net it cuts the route as
#   modelled (4 of 4 loads).  insert_buffer on load pins leaves the route on the net (the loads off it, the new input pin
#   unrouted); add_buffer_on_route on that net then fails (UIED-157 "not fully interconnected").  Rule: the insert_buffer
#   lines are modelled in list order with the add_buffer_on_route ones: on a driver pin the route's source becomes the
#   buffer output and the driver an unrouted net of the buffer input; on loads the loads leave the route (their items
#   become the buffer input, qb_eco_route_rewire) and the buffer output is an unrouted net of them; an insert_buffer
#   input / output pin is a new-buffer pin like an add_buffer_on_route one (qb_eco_route_want: PT's record of a buffer
#   names it as it is at the end of the list).  An add_buffer_on_route line on an unrouted net, or on a routed net an
#   insert_buffer (or a fallback) took loads off, has every buffer applied as the insert_buffer fallback (ICC2 cannot cut
#   it); a fallback buffer's output is an unrouted net of its loads, which a later line may name.  A line naming a load
#   pin of its net is resolved on the net's current driver (logged); a route tree is rooted at a driver only.
# * the move limit (R128).  A buffer moved to the route edge with PT's loads moves ::QB_ECO_MOVE_MAX um at most (measured
#   moves 1.3-2.0 um, r98 / r101); farther, the edge is not where PT timed the buffer: error.
# qb_eco_route_resolve <chg> <out>: <out> = <chg> with those points and without those set_cell_location lines; every
# other line byte-identical, <chg> untouched (but fallback buffers: off their line, as insert_buffer + set_cell_location
# after it); one summary line per resolved layer-0 buffer, per moved buffer (its distance), per buffer on a net with
# another buffer of the list, per fallback, per dropped move, per insert_buffer that changes a modelled net and per line
# resolved to its net's driver + a total.  ::QB_ECO_ABOR_POINTS = {full buffer name {x y} ...}, the route point of every
# buffer applied on its route (um).  Error if a net has no routed wire, an add_buffer_on_route line does not parse or
# names a new buffer's output before that buffer's line, a buffer has no single PT record, names no LEF routing layer,
# moves more than the limit, or a record is inconsistent (above).  Returns <out>.
set ::QB_ECO_MOVE_MAX 5.0   ;# um: largest move of a buffer from PT's point to the route edge with PT's loads (R128)
proc qb_eco_route_resolve {chg out} {
    current_instance
    set ly [dict keys [qb_lef_grid]]
    set rec [dict create]
    if {[file exists [qb_eco_cells_file $chg]]} {
        set fh [open [qb_eco_cells_file $chg]]
        foreach l [split [read $fh] "\n"] { if {$l ne ""} { dict lappend rec [lindex $l 0] [lsort -unique [lindex $l 2]] } }
        close $fh
    }
    set fh [open $chg]; set t [read $fh]; close $fh
    # the new buffers of the list, wherever their set_cell_location stands: bp = add_buffer_on_route buffer (full name) ->
    # {input output} full pin names; ins / outs = input / output pin -> new buffer (add_buffer_on_route and insert_buffer)
    set bp [dict create]; set ins [dict create]; set outs [dict create]; set locs [dict create]; set sc ""
    foreach l [qb_eco_lines $chg] {
        lassign [qb_eco_parse $l $sc] k f
        switch $k {
            scope { set sc [lindex $f 0] }
            abor {
                foreach {c lc} [lrange $f 1 end] {
                    lassign [qb_eco_buf_pins $lc] pi po
                    dict set bp $c [list $c/$pi $c/$po]; dict set ins $c/$pi $c; dict set outs $c/$po $c
                }
            }
            ins { lassign $f ty o lc nn c; lassign [qb_eco_buf_pins $lc] pi po; dict set ins $c/$pi $c; dict set outs $c/$po $c }
            loc { dict set locs [lindex $f 0] $l }
        }
    }
    # a load pin in the records of two new cells: inconsistent (a pin is on one net)
    set own [dict create]
    dict for {c ls} $rec {
        foreach q [lindex $ls 0] {
            if {[dict exists $own $q]} { error "qb_eco_route_resolve: [file tail $chg] load $q is in the PT records of both [dict get $own $q] and $c ([file tail [qb_eco_cells_file $chg]])" }
            dict set own $q $c
        }
    }
    set ::QB_ECO_ABOR_POINTS [dict create]
    # the route model, array S (qb_eco_route_source / _insert / _take):
    #   trees  live driver pin -> route tree of its pre-ECO net as the lines before changed it; home  source pin -> that key
    #   bare   source pin -> loads of its unrouted net; dirty  routed source pin -> the change that took loads off its route
    #   live   new source pin -> the live driver whose tree, not built yet, it drives; moved  the reverse
    #   pend   live driver -> the changes to its tree not built yet, in list order: {rewire loads pin} | {move from to}
    # done = the new cells inserted in the model; fb = the buffers applied as insert_buffer (fallback)
    array set S {trees {} home {} bare {} dirty {} live {} moved {} pend {}}
    set sc ""; set r {}; set i 0; set nb 0; set nr 0; set nt 0; set nm 0; set nk 0; set ns 0; set nf 0; set ni 0; set mx 0.0
    set done {}; set fb {}
    foreach l [split $t "\n"] {
        incr i
        lassign [qb_eco_parse [string trim $l] $sc] k f
        if {$k eq "scope"} { set sc [lindex $f 0] }
        if {$k eq "loc" && [dict exists $bp [lindex $f 0]]} {
            if {[lindex $f 0] in $fb} { continue }   ;# (written right after its insert_buffer)
            qb_line "eco route [file tail $chg] line $i [lindex $f 0]: set_cell_location of an add_buffer_on_route buffer not applied (stays on its route point)"
            incr nk; continue
        }
        if {$k eq "ins"} {
            incr ni [qb_eco_route_insert $chg $i $f $ins $outs]
            lappend done [lindex $f 4]; lappend r $l; continue
        }
        if {$k ne "abor"} {
            if {[string match add_buffer_on_route* [string trim $l]]} { error "qb_eco_route_resolve: [file tail $chg] line $i does not parse: $l" }
            lappend r $l; continue
        }
        lassign [qb_eco_abor [string trim $l]] p b
        # the line's net: its source pin (the driver it names, or its net's current driver), routed (a tree) or not (bare)
        set pin [qb_eco_route_source $chg $i [lindex $f 0] $outs $ly]
        set bare [dict exists $S(bare) $pin]
        set key [expr {$bare ? "" : [dict get $S(home) $pin]}]
        set why0 ""
        if {$bare} { set why0 "net of $pin unrouted" } elseif {[dict exists $S(dirty) $pin]} { set why0 "net of $pin changed by [dict get $S(dirty) $pin]" }
        # the line's net and the nets its earlier buffers split off: the route the line cuts
        set names [list $pin]
        set v {}; set m 0; set multi [expr {[llength $b] > 5}]; set post {}
        set line [lmap {c lc x y lay} $b { qb_eco_full $sc $c }]
        foreach {c lc x y lay} $b {
            incr nb
            set fc [qb_eco_full $sc $c]
            set want [qb_eco_route_want $chg $rec $ins $done $fc]
            lassign [dict get $bp $fc] bi bo
            set why $why0; set how "at PT's point"; set prior {}; set sp ""
            if {$why eq ""} {
                set tr [dict get $S(trees) $key]
                foreach q [dict keys [dict get $tr src]] { if {[dict exists $outs $q] && [dict exists $bp [dict get $outs $q]]} { lappend prior [dict get $outs $q] } }
                set sp [expr {[llength $prior] ? " as split by the buffers before it ([join $prior {, }])" : ""}]
                set tv [qb_eco_route_view $tr $names]
                if {$lay eq "0"} {
                    lassign [qb_eco_route_point $tv $x $y $ly] lay qx qy d tie s
                    qb_line "eco layer [file tail $chg] line $i $c: ($x $y) 0 -> $lay ($qx $qy) distance $d tie $tie"
                    set x $qx; set y $qy; incr nr; incr m; if {$tie eq "yes"} { incr nt }
                }
                if {$lay ni $ly} { error "qb_eco_route_resolve: [file tail $chg] line $i buffer $c names no routing layer: '$lay'" }
                lassign [qb_eco_route_point $tv $x $y $ly $lay] lay qx qy d tie s
                set pos [qb_eco_route_pos $tv $s $qx $qy]
                set got [qb_eco_route_cut $tv $s $pos]
                if {$got ne $want} {
                    set e [qb_eco_route_edge $tv $want $x $y $ly]
                    if {![llength $e]} {
                        set why "ICC2 gives it [llength $got] loads at ($x $y $lay), no route edge of net [dict get $tr net]$sp has PT's [llength $want]"
                    } else {
                        qb_line "eco route [file tail $chg] line $i $c: ($x $y $lay) loads [llength $got] of PT's [llength $want] -> ([lrange $e 1 2] [lindex $e 0]) loads = PT's, moved [lindex $e 3] um (limit $::QB_ECO_MOVE_MAX)"
                        if {[lindex $e 3] > $::QB_ECO_MOVE_MAX} {
                            error "qb_eco_route_resolve: [file tail $chg] line $i buffer $fc: the route edge with PT's loads is [lindex $e 3] um from PT's point ($x $y $lay), over the limit $::QB_ECO_MOVE_MAX um (not the point PT timed)"
                        }
                        lassign $e lay x y d s; set pos [qb_eco_route_pos $tv $s $x $y]; incr nm; incr m
                        set how "moved $d um"; set mx [expr {max($mx, $d)}]
                    }
                }
            }
            if {$why ne ""} {
                # fallback (R112, PI decision): insert_buffer on PT's load pins, PT's location re-applied; its output an
                # unrouted net of them (R128), so a new buffer of a later line that PT's record drives takes its loads
                # from it (want holds them); one of this line's buffers would be cut out of the route first: error
                set early [lmap q [lindex [dict get $rec $fc] 0] { expr {[dict exists $ins $q] && [dict get $ins $q] ni $done && [dict get $ins $q] in $line ? $q : [continue]} }]
                if {[llength $early]} {
                    error "qb_eco_route_resolve: [file tail $chg] line $i buffer $fc: $why, and its PT record drives a buffer of its own line not inserted yet ([join $early {, }]): no insert_buffer fallback"
                }
                # (an empty record, r91b [M] U_PTECO_DRC_BUF20 before R92, would be an insert_buffer on nothing)
                if {![llength $want]} { error "qb_eco_route_resolve: [file tail $chg] line $i buffer $fc: $why, and its PT record has no load: no insert_buffer fallback" }
                set e [qb_eco_route_take $key $names $want $bi]
                if {[llength $e] != 1} {
                    error "qb_eco_route_resolve: [file tail $chg] line $i buffer $fc: PT's [llength $want] loads are not all on one net of $pin$sp (inconsistent record, no insert_buffer fallback): [lindex $e 1]"
                }
                set rel [string length [qb_eco_full $sc ""]]
                lappend post "insert_buffer \[qb_eco_objects {[lmap q $want { string range $q $rel end }]}\] $lc -new_cell_names {$c}"
                if {[dict exists $locs $fc]} { lappend post [dict get $locs $fc] }
                qb_line "eco route [file tail $chg] line $i $c: fallback: $why -> insert_buffer on PT's load pins, PT's set_cell_location [expr {[dict exists $locs $fc] ? "re-applied" : "none (placed by place_eco_cells)"}]"
                dict set S(bare) $bo $want; dict set S(dirty) [lindex $e 0] "line $i fallback $c"
                lappend done $fc; lappend fb $fc; incr nf; incr m
                continue
            }
            if {$multi || [llength $prior]} {
                qb_line "eco route [file tail $chg] line $i $c: net of $pin after [llength $prior] buffers {$prior}: loads [llength $want] = PT's at ($x $y $lay), $how"
                incr ns
            }
            dict set S(trees) $key [qb_eco_route_split $tr $s $pos $bi $bo]
            dict set S(home) $bo $key; lappend names $bo; lappend done $fc
            lappend v $c $lc $x $y $lay
            dict set ::QB_ECO_ABOR_POINTS $fc [list $x $y]
        }
        if {$m} { set l [string map [list "\{$b\}" "\{ $v\}"] $l] }
        # the fallback buffers after the line's own (ICC2 cuts the line's route intact, then moves PT's loads)
        if {[llength $v]} { lappend r $l }
        lappend r {*}$post
    }
    file mkdir [file dirname $out]
    set fh [open $out w]; puts -nonewline $fh [join $r "\n"]; close $fh
    qb_line "eco route [file tail $chg]: add_buffer_on_route buffers $nb, layer 0 resolved $nr (ties $nt), load set checked $nb, moved $nm (max $mx um, limit $::QB_ECO_MOVE_MAX), on a shared net $ns, insert_buffer fallback $nf, set_cell_location not applied $nk, insert_buffer lines on a modelled net $ni -> $out"
    return $out
}
# the objects <names> (full names under the current instance) of a fallback insert_buffer: each a pin or a port
# (PrimeTime's load record holds output ports, R92); error if one is neither
proc qb_eco_objects {names} {
    set o {}
    foreach q $names {
        set x [get_pins -quiet $q]
        if {![sizeof_collection $x]} { set x [get_ports -quiet $q] }
        if {![sizeof_collection $x]} { error "qb_eco_objects: load $q of a fallback insert_buffer is no pin and no port" }
        lappend o $x
    }
    return [add_to_collection {} $o]
}
# Route model of qb_eco_route_resolve (array S of the caller).  qb_eco_route_source <chg> <i> <p> <outs> <ly>: the source
# pin of the net of the pin <p> an add_buffer_on_route line names (<p> itself if it drives a net of the model, else its net's
# current driver), its tree built if it has none yet
proc qb_eco_route_source {chg i p outs ly} {
    upvar 1 S S
    set p [qb_eco_canon $p]
    if {[dict exists $S(home) $p] || [dict exists $S(bare) $p]} { return $p }
    if {[dict exists $S(live) $p]} { qb_eco_route_build [dict get $S(live) $p] $ly; return $p }
    if {[dict exists $outs $p]} { error "qb_eco_route_resolve: [file tail $chg] line $i names the output $p of [dict get $outs $p] before that buffer's line" }
    if {![qb_eco_is_driver $p]} {
        set s [qb_eco_route_owner $p]
        qb_line "eco route [file tail $chg] line $i: $p is a load of its net, not its driver: resolved on the net of its driver $s"
        return [qb_eco_route_source $chg $i $s $outs $ly]
    }
    qb_eco_route_build $p $ly
    return $p
}
# the object name of the pin or port <p> names in the block (PT escapes the separators of flat names in some lines and not in
# others, r91b [M]: u_core\/u_pbf\/p0_reg_106_/Q and u_core/u_pbf/p0_reg_106_/Q for one pin), <p> if there is none (a pin
# of a new cell)
proc qb_eco_canon {p} {
    set q [get_pins -quiet $p]; if {![sizeof_collection $q]} { set q [get_ports -quiet $p] }
    return [expr {[sizeof_collection $q] ? [get_object_name $q] : $p}]
}
# 1 if <p> drives its net: an output pin or an input port; error if it is neither a pin nor a port
proc qb_eco_is_driver {p} {
    set q [get_pins -quiet $p]
    if {[sizeof_collection $q]} { return [expr {[get_attribute $q direction] eq "out"}] }
    set q [get_ports -quiet $p]
    if {![sizeof_collection $q]} { error "qb_eco_is_driver: $p is no pin and no port" }
    return [expr {[get_attribute $q direction] eq "in"}]
}
# the tree of live driver <x>, with the changes of the lines before applied (pend)
proc qb_eco_route_build {x ly} {
    upvar 1 S S
    set t [qb_eco_route_tree $x $ly]
    if {[dict exists $S(pend) $x]} {
        foreach op [dict get $S(pend) $x] {
            lassign $op k a b
            if {$k eq "move"} { dict set t src $b [dict get $t src $a]; dict unset t src $a; continue }
            set e [qb_eco_route_rewire $t [dict keys [dict get $t src]] $a $b]
            if {[llength $e] != 1} { error "qb_eco_route_build: $x: loads {$a} of $b not on one net of the route: [lindex $e 1]" }
            set t [lindex $e 0 0]
        }
        dict unset S(pend) $x
    }
    dict set S(trees) $x $t
    foreach s [dict keys [dict get $t src]] { dict set S(home) $s $x; dict unset S(live) $s }
}
# the source pin of the net that load <q> is on now: an unrouted net of the model, a net of a tree, or the net of its live
# driver (followed through the insert_buffer lines on driver pins before)
proc qb_eco_route_owner {q} {
    upvar 1 S S
    dict for {s ls} $S(bare) { if {$q in $ls} { return $s } }
    set o [get_pins -quiet $q]; if {![sizeof_collection $o]} { set o [get_ports -quiet $q] }
    set keys [dict keys $S(trees)]
    if {[sizeof_collection $o]} {
        set n [get_nets -quiet -of_objects $o]
        set d [add_to_collection [get_pins -quiet -leaf -of_objects $n -filter "direction==out"] [get_ports -quiet -of_objects $n -filter "direction==in"]]
        if {[sizeof_collection $d] != 1} { error "qb_eco_route_owner: $q: not one driver on its net" }
        set x [get_object_name $d]
        if {![dict exists $S(trees) $x]} {
            while {[dict exists $S(moved) $x]} { set x [dict get $S(moved) $x] }
            return $x
        }
        set keys [list $x]
    }
    foreach x $keys {
        set t [dict get $S(trees) $x]
        dict for {s from} [dict get $t src] {
            foreach k [dict keys [qb_eco_route_reach [dict get $t adj] -1 {} {} $from]] {
                if {[dict exists $t load $k] && [dict get $t load $k] eq $q} { return $s }
            }
        }
    }
    error "qb_eco_route_owner: $q is on no net of the route model"
}
# the model after the insert_buffer line of fields <f> (qb_eco_parse ins); returns 1 if it changed a net with a tree
proc qb_eco_route_insert {chg i f ins outs} {
    upvar 1 S S
    lassign $f ty o lc nn c
    set o [lmap q $o { qb_eco_canon $q }]
    lassign [qb_eco_buf_pins $lc] pi po; set bi $c/$pi; set bo $c/$po
    if {[llength $o] == 1 && ([dict exists $outs $o] || (![dict exists $ins $o] && [qb_eco_is_driver $o]))} {
        # on a driver pin: the route goes to the buffer output, the driver keeps an unrouted net of the buffer input
        if {[dict exists $S(bare) $o]} {
            dict set S(bare) $bo [dict get $S(bare) $o]; set tr 0
        } elseif {[dict exists $S(home) $o]} {
            set x [dict get $S(home) $o]
            dict set S(trees) $x src $bo [dict get $S(trees) $x src $o]; dict unset S(trees) $x src $o
            dict set S(home) $bo $x; dict unset S(home) $o; set tr 1
        } else {
            if {[dict exists $outs $o] && ![dict exists $S(live) $o]} { error "qb_eco_route_resolve: [file tail $chg] line $i names the output $o of [dict get $outs $o] before that buffer's line" }
            set x [expr {[dict exists $S(live) $o] ? [dict get $S(live) $o] : $o}]
            dict lappend S(pend) $x [list move $o $bo]
            dict set S(live) $bo $x; dict unset S(live) $o; dict set S(moved) $o $bo; set tr 0
        }
        if {[dict exists $S(dirty) $o]} { dict set S(dirty) $bo [dict get $S(dirty) $o]; dict unset S(dirty) $o }
        dict set S(bare) $o [list $bi]
        if {$tr} { qb_line "eco route [file tail $chg] line $i $c: insert_buffer on driver $o: its route now driven by $bo" }
        return $tr
    }
    # on loads: they leave the route for the buffer output (an unrouted net), the buffer input joins the route
    set s [lsort -unique [lmap q $o { qb_eco_route_owner $q }]]
    if {[llength $s] != 1} { error "qb_eco_route_resolve: [file tail $chg] line $i insert_buffer $c: loads {$o} on the nets of several drivers {$s}" }
    set tr 0
    if {[dict exists $S(bare) $s]} {
        dict set S(bare) $s [concat [lmap q [dict get $S(bare) $s] { expr {$q in $o ? [continue] : $q} }] $bi]
    } elseif {[dict exists $S(home) $s]} {
        set x [dict get $S(home) $s]
        set e [qb_eco_route_rewire [dict get $S(trees) $x] [list $s] $o $bi]
        if {[llength $e] != 1} { error "qb_eco_route_resolve: [file tail $chg] line $i insert_buffer $c: [lindex $e 1]" }
        dict set S(trees) $x [lindex $e 0 0]; dict set S(dirty) $s "line $i insert_buffer $c"; set tr 1
        qb_line "eco route [file tail $chg] line $i $c: insert_buffer on [llength $o] loads of the net of $s: off its route (no add_buffer_on_route on it after this line)"
    } else {
        dict lappend S(pend) [expr {[dict exists $S(live) $s] ? [dict get $S(live) $s] : $s}] [list rewire $o $bi]
        dict set S(dirty) $s "line $i insert_buffer $c"
    }
    dict set S(bare) $bo $o
    return $tr
}
# fallback buffer input <bi> takes PT's loads <want> off the net of one of the line's sources <names> (tree <key>, or
# unrouted nets): {source} of that net; else {{} reason}
proc qb_eco_route_take {key names want bi} {
    upvar 1 S S
    foreach n $names {
        if {![dict exists $S(bare) $n]} continue
        set ls [dict get $S(bare) $n]
        if {[llength [lmap q $want { expr {$q in $ls ? [continue] : $q} }]]} continue
        dict set S(bare) $n [concat [lmap q $ls { expr {$q in $want ? [continue] : $q} }] $bi]
        return [list $n]
    }
    if {$key eq ""} { return [list {} "not on the unrouted net of [join $names {, }]: [lmap q $want { expr {$q in [dict get $S(bare) [lindex $names 0]] ? [continue] : $q} }]"] }
    set e [qb_eco_route_rewire [dict get $S(trees) $key] $names $want $bi]
    if {[llength $e] != 1} { return $e }
    dict set S(trees) $key [lindex $e 0 0]
    return [list [lindex $e 0 1]]
}
# input and output pin of the buffer lib cell <ref>: {in out}, one signal pin each, error otherwise
proc qb_eco_buf_pins {ref} {
    set lc [index_collection [get_lib_cells -quiet */$ref] 0]
    if {![sizeof_collection $lc]} { error "qb_eco_buf_pins: no lib cell $ref" }
    foreach d {in out} {
        set q($d) [get_attribute -quiet [get_lib_pins -quiet -of_objects $lc -filter "direction==$d && port_type==signal"] name]
        if {[llength $q($d)] != 1} { error "qb_eco_buf_pins: $ref has signal $d pins {$q($d)}, not one" }
    }
    return [list $q(in) $q(out)]
}
# PT's load set of new buffer <c> (full name) on the route as modelled now: its single record of <rec>, each input pin
# of <ins> (pin -> new buffer) whose buffer is not in <done> (not inserted yet) replaced by that buffer's set, recursively;
# error on a buffer without a single record or buffers driving each other
proc qb_eco_route_want {chg rec ins done c {above {}}} {
    set rf [file tail [qb_eco_cells_file $chg]]
    if {$c in $above} { error "qb_eco_route_resolve: [file tail $chg] buffers [join $above { -> }] -> $c drive each other in $rf" }
    if {![dict exists $rec $c] || [llength [dict get $rec $c]] != 1} { error "qb_eco_route_resolve: [file tail $chg] buffer $c: no single PT record in $rf" }
    set w {}
    foreach l [lindex [dict get $rec $c] 0] {
        if {[dict exists $ins $l] && [dict get $ins $l] ni $done} {
            lappend w {*}[qb_eco_route_want $chg $rec $ins $done [dict get $ins $l] [concat $above $c]]
        } else { lappend w $l }
    }
    return [lsort -unique $w]
}
# add_buffer_on_route buffers vs their route points (R108; eco.tcl): qb_eco_abor_where = {cell {cx cy} ...}, the bbox centre
# (um) of each buffer of ::QB_ECO_ABOR_POINTS now; qb_eco_abor_report <step> <where>: one line per buffer (route point,
# centre as placed = <where>, centre now, distance of each from the route point) + a max line
proc qb_eco_abor_where {} {
    set w {}
    dict for {c p} $::QB_ECO_ABOR_POINTS {
        lassign [join [get_attribute [get_cells $c] bbox]] x0 y0 x1 y1
        lappend w $c [list [expr {($x0 + $x1) / 2.0}] [expr {($y0 + $y1) / 2.0}]]
    }
    return $w
}
proc qb_eco_abor_report {step w0} {
    set mx 0.0
    foreach {c q} [qb_eco_abor_where] {
        lassign [dict get $::QB_ECO_ABOR_POINTS $c] px py; lassign [dict get $w0 $c] ax ay; lassign $q bx by
        set da [expr {hypot($ax - $px, $ay - $py)}]; set db [expr {hypot($bx - $px, $by - $py)}]; set mx [expr {max($mx, $db)}]
        qb_line [format "%s abor %s: route point (%.3f %.3f) centre placed (%.3f %.3f) %.3f um, legalised (%.3f %.3f) %.3f um" $step $c $px $py $ax $ay $da $bx $by $db]
    }
    qb_line [format "%s abor buffers %d: max legalised centre distance from the route point %.3f um" $step [dict size $::QB_ECO_ABOR_POINTS] $mx]
}
# Route tree of the net of <pin> (driver pin or input port) in database units, for qb_eco_route_*: a dict of
#   net   net name             it    items {layer x0 y0 x1 y1}: wire segments, via layers, pin / terminal shapes, other shapes
#   adj   per item the items it touches (same layer, closed rectangles; a via's two layers; the shapes of one pin)
#   seg   wire segment item -> {axis(h|v) centre c0 c1 layer index}: path segments on a LEF routing layer of <ly>
#   src   source name -> its items: <pin> -> the items of <pin> (qb_eco_route_split adds each new buffer's output pin)
#   load  item -> name of a load (leaf input pin, output port; qb_eco_route_split adds each new buffer's input pin)
proc qb_eco_route_tree {pin ly} {
    set u $::QB_DBU
    set dp [qb_eco_driver $pin]
    if {![qb_eco_is_driver $pin]} { error "qb_eco_route_tree: $pin is not the driver of its net (a tree is rooted at the driver)" }
    set n [get_nets -quiet -of_objects $dp]
    if {![sizeof_collection $n]} { error "qb_eco_route_tree: $pin is on no net" }
    set it {}; set seg [dict create]; set lk {}; set drv {}; set load [dict create]
    foreach_in_collection s [get_shapes -quiet -of_objects $n] {
        set lay [get_attribute $s layer_name]
        set bb [lmap v [join [get_attribute $s bbox]] { expr {round($v * $u)} }]
        if {[get_attribute $s shape_type] ne "path"} { lappend it [list $lay {*}$bb]; continue }
        set pts [lmap q [get_attribute $s points] { lmap v $q { expr {round($v * $u)} } }]
        set h [expr {[get_attribute $s width] * $u / 2.0}]
        foreach a [lrange $pts 0 end-1] b [lrange $pts 1 end] {
            lassign $a ax ay; lassign $b bx by
            if {$ax != $bx && $ay != $by} { error "qb_eco_route_tree: $pin: non-Manhattan wire segment on $lay" }
            set x0 [expr {min($ax, $bx)}]; set x1 [expr {max($ax, $bx)}]; set y0 [expr {min($ay, $by)}]; set y1 [expr {max($ay, $by)}]
            # a two-point path is its bbox (its own end extensions); a longer one per segment, half the width around it
            set rc [expr {[llength $pts] == 2 ? $bb : [list [expr {$x0 - $h}] [expr {$y0 - $h}] [expr {$x1 + $h}] [expr {$y1 + $h}]]}]
            if {[set li [lsearch -exact $ly $lay]] >= 0} {
                dict set seg [llength $it] [expr {$ay == $by ? [list h $ay $x0 $x1 $li] : [list v $ax $y0 $y1 $li]}]
            }
            lappend it [list $lay {*}$rc]
        }
    }
    foreach_in_collection v [get_vias -quiet -of_objects $n] {
        set bb [lmap c [join [get_attribute $v bbox]] { expr {round($c * $u)} }]
        lappend lk [list [llength $it] [expr {[llength $it] + 1}]]
        lappend it [list [get_attribute $v lower_layer_name] {*}$bb] [list [get_attribute $v upper_layer_name] {*}$bb]
    }
    foreach {cl ld} {pin in port out} {
        set qs [expr {$cl eq "pin" ? [get_pins -quiet -leaf -of_objects $n] : [get_ports -quiet -of_objects $n]}]
        foreach_in_collection q $qs {
            set nm [get_object_name $q]; set k0 [llength $it]
            foreach_in_collection s [expr {$cl eq "pin" ? [get_shapes -quiet -of_objects $q] : [get_terminals -quiet -of_objects $q]}] {
                if {[llength $it] > $k0} { lappend lk [list $k0 [llength $it]] }
                if {$nm eq [get_object_name $dp]} { lappend drv [llength $it] } \
                elseif {[get_attribute $q direction] eq $ld} { dict set load [llength $it] $nm }
                lappend it [list [get_attribute $s [expr {$cl eq "pin" ? "layer_name" : "layer.name"}]] {*}[lmap c [join [get_attribute $s bbox]] { expr {round($c * $u)} }]]
            }
        }
    }
    if {![llength $drv]} { error "qb_eco_route_tree: $pin has no pin shape" }
    set adj [dict create]
    for {set k 0} {$k < [llength $it]} {incr k} { dict set adj $k {} }
    foreach e $lk { lassign $e a b; dict lappend adj $a $b; dict lappend adj $b $a }
    set bl [dict create]; set k 0
    foreach e $it { dict lappend bl [lindex $e 0] $k; incr k }
    dict for {lay ks} $bl {
        foreach a $ks {
            foreach b $ks {
                if {$b <= $a || ![qb_eco_route_touch [lrange [lindex $it $a] 1 4] [lrange [lindex $it $b] 1 4]]} continue
                dict lappend adj $a $b; dict lappend adj $b $a
            }
        }
    }
    return [dict create net [get_object_name $n] it $it adj $adj seg $seg src [dict create $pin $drv] load $load]
}
proc qb_eco_route_touch {a b} {
    lassign $a ax0 ay0 ax1 ay1; lassign $b bx0 by0 bx1 by1
    expr {$ax0 <= $bx1 && $bx0 <= $ax1 && $ay0 <= $by1 && $by0 <= $ay1}
}
# nearest point of the tree's wire segment centre lines to (x, y) um, on the LEF layers <ly> (or on layer <only>):
# {layer x y distance tie segment}; candidates ordered by distance, LEF layer order, x, y
proc qb_eco_route_point {t x y ly {only ""}} {
    set u $::QB_DBU; set px [expr {round($x * $u)}]; set py [expr {round($y * $u)}]
    set c {}
    dict for {k g} [dict get $t seg] {
        lassign $g ax cc c0 c1 li
        if {$only ne "" && [lindex $ly $li] ne $only} continue
        set w [expr {min(max($ax eq "h" ? $px : $py, $c0), $c1)}]
        lassign [expr {$ax eq "h" ? [list $w $cc] : [list $cc $w]}] qx qy
        lappend c [list [expr {($qx - $px) ** 2 + ($qy - $py) ** 2}] $li $qx $qy $k]
    }
    if {![llength $c]} { error "qb_eco_route_point: net [dict get $t net] has no routed wire[expr {$only eq "" ? "" : " on $only"}] (add_buffer_on_route at $x $y)" }
    foreach k {3 2 1 0} { set c [lsort -integer -index $k $c] }
    lassign [lindex $c 0] d2 li qx qy s
    set tie no
    foreach e [lrange $c 1 end] {
        if {[lindex $e 0] != $d2} break
        if {[lrange $e 1 3] ne [list $li $qx $qy]} { set tie yes; break }
    }
    return [list [lindex $ly $li] [format %.3f [expr {$qx / double($u)}]] [format %.3f [expr {$qy / double($u)}]] \
        [format %.3f [expr {sqrt($d2) / $u}]] $tie $s]
}
proc qb_eco_route_pos {t s x y} {   # position (database units) of the point (x, y) um along segment s
    expr {round(([lindex [dict get $t seg $s] 0] eq "h" ? $x : $y) * $::QB_DBU)}
}
# wire segment <s> cut at position <p> (database units along it): {ra na rb nb down}, its two parts A (low side) and B as
# rectangles and the neighbours of s each touches (each part touches what it overlaps, not the other part), down = the
# part no driver of the tree reaches (A or B), "" if a driver reaches both (another shape bridges the cut, e.g. a via on
# it) or neither
proc qb_eco_route_parts {t s p} {
    set it [dict get $t it]; set adj [dict get $t adj]
    lassign [lrange [lindex $it $s] 1 4] x0 y0 x1 y1
    lassign [expr {[lindex [dict get $t seg $s] 0] eq "h" ? [list [list $x0 $y0 $p $y1] [list $p $y0 $x1 $y1]] \
        : [list [list $x0 $y0 $x1 $p] [list $x0 $p $x1 $y1]]}] ra rb
    set na {}; set nb {}
    foreach k [dict get $adj $s] {
        set r [lrange [lindex $it $k] 1 4]
        if {[qb_eco_route_touch $ra $r]} { lappend na $k }
        if {[qb_eco_route_touch $rb $r]} { lappend nb $k }
    }
    set reach [qb_eco_route_reach $adj $s $na $nb [concat {*}[dict values [dict get $t src]]]]
    set ia [dict exists $reach A]; set ib [dict exists $reach B]
    return [list $ra $na $rb $nb [expr {$ia == $ib ? "" : ($ia ? "B" : "A")}]]
}
# sorted loads downstream of a cut of wire segment <s> at position <p>: the loads of the part no driver reaches (new
# buffers' input pins of qb_eco_route_split included), none if a driver reaches both
proc qb_eco_route_cut {t s p} {
    lassign [qb_eco_route_parts $t $s $p] ra na rb nb dn
    if {$dn eq ""} { return {} }
    set l {}
    foreach k [dict keys [qb_eco_route_reach [dict get $t adj] $s $na $nb $dn]] {
        if {[dict exists $t load $k]} { lappend l [dict get $t load $k] }
    }
    return [lsort -unique $l]
}
# the tree after a buffer is inserted at the cut of segment <s> at <p>, as add_buffer_on_route does it: the driver-side
# part keeps item s and gets the buffer's input pin <in> as a load, the downstream part (a new item) is driven by its
# output pin <out> (a new source); the two parts no longer touch.  Both pins are point items at the cut.  Error if the
# cut does not split the route.
proc qb_eco_route_split {t s p in out} {
    lassign [qb_eco_route_parts $t $s $p] ra na rb nb dn
    if {$dn eq ""} { error "qb_eco_route_split: net [dict get $t net]: a buffer at $p on segment $s does not split the route" }
    lassign [expr {$dn eq "B" ? [list $ra $na $rb $nb] : [list $rb $nb $ra $na]}] ru nu rd nd
    set it [dict get $t it]; set adj [dict get $t adj]
    lassign [dict get $t seg $s] ax cc c0 c1 li
    lassign [expr {$ax eq "h" ? [list $p $cc] : [list $cc $p]}] qx qy
    set lay [lindex $it $s 0]; set d [llength $it]; set bi [expr {$d + 1}]; set bo [expr {$d + 2}]
    lset it $s [list $lay {*}$ru]
    lappend it [list $lay {*}$rd] [list $lay $qx $qy $qx $qy] [list $lay $qx $qy $qx $qy]
    lassign [expr {$dn eq "B" ? [list [list $c0 $p] [list $p $c1]] : [list [list $p $c1] [list $c0 $p]]}] cu cd
    dict set t seg $s [list $ax $cc {*}$cu $li]
    dict set t seg $d [list $ax $cc {*}$cd $li]
    foreach k [dict get $adj $s] { dict set adj $k [lsearch -all -inline -not -exact [dict get $adj $k] $s] }
    foreach k $nu { dict lappend adj $k $s }
    foreach k $nd { dict lappend adj $k $d }
    dict set adj $s [concat $nu $bi]; dict set adj $d [concat $nd $bo]; dict set adj $bi $s; dict set adj $bo $d
    dict set t it $it; dict set t adj $adj
    dict set t load $bi $in; dict set t src $out $bo
    return $t
}
# the tree after buffer input <in> took the loads <want> off the route (an insert_buffer line or the insert_buffer fallback
# of qb_eco_route_resolve): <want> all on the net of one source of <names> (names that are no source of the tree skipped),
# their items renamed <in>: {{tree source}}; else {{} reason}
proc qb_eco_route_rewire {t names want in} {
    set adj [dict get $t adj]; set all {}
    foreach n $names {
        if {![dict exists $t src $n]} continue
        set hit [dict create]
        foreach k [dict keys [qb_eco_route_reach $adj -1 {} {} [dict get $t src $n]]] {
            if {![dict exists $t load $k]} continue
            set q [dict get $t load $k]; lappend all $q
            if {$q in $want} { dict lappend hit $q $k }
        }
        if {[dict size $hit] != [llength $want]} continue
        dict for {q ks} $hit { foreach k $ks { dict set t load $k $in } }
        return [list [list $t $n]]
    }
    set miss [lmap q $want { expr {$q in $all ? [continue] : $q} }]
    return [list {} [expr {[llength $miss] ? "not on it: $miss" : "split over the nets of [join $names {, }]"}]]
}
# the tree with its wire segments restricted to the nets of the sources <names> (the route items reached from them)
proc qb_eco_route_view {t names} {
    set from {}
    foreach n $names { lappend from {*}[dict get $t src $n] }
    set reach [qb_eco_route_reach [dict get $t adj] -1 {} {} $from]
    dict set t seg [dict filter [dict get $t seg] script {k g} { dict exists $reach $k }]
    return $t
}
proc qb_eco_route_reach {adj s na nb from} {   # items reached from <from> with segment s replaced by its parts A, B
    set seen [dict create]; set q $from
    foreach k $q { dict set seen $k 1 }
    while {[llength $q]} {
        set q [lassign $q k]
        if {$k eq "A"} { set nx $na } elseif {$k eq "B"} { set nx $nb } else {
            set nx {}
            foreach j [dict get $adj $k] {
                if {$j != $s} { lappend nx $j; continue }
                if {$k in $na} { lappend nx A }
                if {$k in $nb} { lappend nx B }
            }
        }
        foreach j $nx { if {![dict exists $seen $j]} { dict set seen $j 1; lappend q $j } }
    }
    return $seen
}
# the route edge whose downstream loads are exactly <want>: {layer x y distance segment} of the middle of the gap between
# two neighbours along a wire segment (strictly inside the segment, touching nothing else) nearest to (x, y) um; ties to
# the lower LEF layer, x, y; {} if no edge has that load set
proc qb_eco_route_edge {t want x y ly} {
    set u $::QB_DBU; set px [expr {round($x * $u)}]; set py [expr {round($y * $u)}]
    set it [dict get $t it]; set c {}
    dict for {s g} [dict get $t seg] {
        lassign $g ax cc c0 c1 li
        set i [expr {$ax eq "h" ? 1 : 2}]
        set iv {}
        set e [lindex $it $s]; set j [expr {$i + 2}]
        foreach k [dict get $t adj $s] {
            set r [lindex $it $k]
            lappend iv [list [expr {max([lindex $r $i], [lindex $e $i])}] [expr {min([lindex $r $j], [lindex $e $j])}]]
        }
        set hi {}
        foreach v [lsort -real -index 0 $iv] {
            lassign $v a b
            if {$hi ne "" && $a > $hi} {
                set p [expr {round(($hi + $a) / 2.0)}]
                if {$p > $hi && $p < $a && $p >= $c0 && $p <= $c1 && [qb_eco_route_cut $t $s $p] eq $want} {
                    lassign [expr {$ax eq "h" ? [list $p $cc] : [list $cc $p]}] qx qy
                    lappend c [list [expr {($qx - $px) ** 2 + ($qy - $py) ** 2}] $li $qx $qy $s]
                }
            }
            if {$hi eq "" || $b > $hi} { set hi $b }
        }
    }
    if {![llength $c]} { return {} }
    foreach k {3 2 1 0} { set c [lsort -integer -index $k $c] }
    lassign [lindex $c 0] d2 li qx qy s
    return [list [lindex $ly $li] [format %.3f [expr {$qx / double($u)}]] [format %.3f [expr {$qy / double($u)}]] \
        [format %.3f [expr {sqrt($d2) / $u}]] $s]
}
# leaf cells driven directly by the input ports <globs> that are registers or drive a register input:
# {cells n_ports n_register n_combinational}
proc qb_hold_reserve_cells {globs} {
    set ports [get_ports $globs -filter "direction==in"]
    if {![sizeof_collection $ports]} { error "qb_hold_reserve: no input port matches $globs" }
    set sel {}; set nreg 0; set ncmb 0
    foreach_in_collection c [get_cells -quiet -of_objects [get_pins -quiet -leaf -of_objects [get_nets -of_objects $ports] -filter "direction==in"]] {
        if {[get_attribute $c is_sequential] eq "true"} { incr nreg; lappend sel $c; continue }
        set o [get_nets -quiet -of_objects [get_pins -quiet -of_objects $c -filter "direction==out"]]
        if {![sizeof_collection $o]} continue
        set r [get_cells -quiet -of_objects [get_pins -quiet -leaf -of_objects $o -filter "direction==in"] -filter "is_sequential==true"]
        if {[sizeof_collection $r]} { incr ncmb; lappend sel $c }
    }
    if {![llength $sel]} { error "qb_hold_reserve: no cell selected on $globs" }
    return [list [get_cells $sel] [sizeof_collection $ports] $nreg $ncmb]
}
proc qb_pg_check {step} {
    lassign [qb_pg_strap $::QB_PG_PIN] dir w pitch off
    lassign [get_attribute [current_block] boundary_bbox] d0 d1
    lassign [get_attribute [get_core_area] bbox] c0 c1
    set bad {}
    foreach net {VSS VDD} {
        set ys {}
        foreach_in_collection t [get_terminals -quiet -of_objects [get_ports $net]] {
            lassign [get_attribute $t bbox] p0 p1
            set ly [get_attribute $t layer.name]
            if {$ly ne $::QB_PG_PIN || abs([lindex $p1 1] - [lindex $p0 1] - $w) > 1e-6
                || abs([lindex $p0 0] - [lindex $d0 0]) > 1e-6 || abs([lindex $p1 0] - [lindex $d1 0]) > 1e-6} {
                lappend bad "$net:$ly:[list $p0 $p1]"; continue
            }
            lappend ys [format %.3f [lindex $p0 1]]
        }
        set ys [lsort -real $ys]
        set ex [qb_pg_expect $::QB_PG_PIN $net [lindex $c0 1] [lindex $c1 1]]
        if {$ys ne $ex} { lappend bad "$net y [lrange $ys 0 2].. ([llength $ys]) vs [lrange $ex 0 2].. ([llength $ex])" }
        set n($net) [llength $ys]
    }
    qb_line "$step pg_pins [expr {[llength $bad] ? "FAIL" : "ok"}] layer $::QB_PG_PIN w $w pitch $pitch VSS $n(VSS) from [format %.3f [expr {[lindex $c0 1] + $off}]] VDD $n(VDD) from [format %.3f [expr {[lindex $c0 1] + $off + $pitch / 2.0}]] bad [llength $bad] [lrange $bad 0 3]"
    if {[llength $bad]} { error "QB PG pins off the chip grid: [lrange $bad 0 3]" }
}
# PG connectivity gate (R109; hunt round 12: only floorplan.tcl reported check_pg_connectivity, without the standard
# cells, and nothing gated it; route.tcl after the route closure, eco.tcl after each round's, i.e. on the layout written
# out, gated by signoff/verdict.py pnr_pg_<route|eco>).  check_pg_connectivity -check_std_cell_pins all ->
# rpt/<step>_pg_conn.rpt: every "Number of floating <objects>: N" count of the VDD and VSS sections 0 (wires, vias, std
# cells, macros, pads, terminals, blocks; a section or count missing = NA, which fails), and every standard-cell PG pin on
# a net (logical: [M] tau14 copy of rgf51c41ba route, a VDD pin disconnect_net-ed is invisible to check_pg_connectivity,
# 0 floating, and counted here, 1 of 4658 pins).  Error otherwise, one summary line.
# qb_pg_conn_counts <report>: {<net>:<objects> N ...} of the floating counts, NA for a missing section / count
set ::QB_PG_FLOATING {wires vias {std cells} {hard macros} {I/O pads} terminals {hierarchical blocks}}
proc qb_pg_conn_counts {t} {
    set r {}
    foreach net {VDD VSS} {
        set b [expr {[regexp "Verify net $net connectivity\\*+\n(\[^*\]*)" $t -> b] ? $b : ""}]
        foreach k $::QB_PG_FLOATING {
            lappend r $net:[string map {{ } _ / {}} $k] [expr {[regexp -line "^\\s*Number of floating [string map {/ \\/} $k]: (\\d+)\\s*$" $b -> n] ? $n : "NA"}]
        }
    }
    return $r
}
proc qb_pg_connect {step} {
    redirect -variable t { check_pg_connectivity -check_std_cell_pins all }
    set h [open $::R/rpt/${step}_pg_conn.rpt w]; puts $h $t; close $h
    set c [qb_pg_conn_counts $t]
    set pg [get_pins -quiet -of_objects [get_flat_cells -quiet] -filter "port_type==power || port_type==ground"]
    set un [filter_collection $pg "undefined(net)"]
    set bad [dict keys [dict filter $c script {k v} { expr {$v ne "0"} }]]
    if {[sizeof_collection $un]} { lappend bad "unconnected_pg_pins [lrange [get_object_name $un] 0 2]" }
    qb_line "$step pg_connectivity: floating [join [lmap {k v} $c { string cat $k " " $v }] {, }]; std-cell pg_pins [sizeof_collection $pg] unconnected [sizeof_collection $un]: [expr {[llength $bad] ? "FAIL ([join $bad {, }])" : "PASS"}]"
    if {[llength $bad]} { error "$step: PG connectivity gate failed ([join $bad {, }]; rpt/${step}_pg_conn.rpt)" }
}
# Kit routing grid (R92): {layer {direction pitch offset} ...} of the LEF routing layers that state PITCH and OFFSET
# (the tech section of site/pnr.tcl QC_PNR_LEF, before its first MACRO; of a two-value "x y" form the value across the
# wires).  LEF: the tracks of a layer run at row origin + OFFSET + k PITCH, and the cell pins are drawn for that.
proc qb_lef_grid {} {
    set f [open $::QC_PNR_LEF]; set g {}; set ly {}
    while {[gets $f l] >= 0} {
        if {[regexp {^\s*MACRO\s} $l]} break
        if {$ly eq ""} {
            if {[regexp {^\s*LAYER\s+(\S+)\s*$} $l -> ly]} { array unset a }
            continue
        }
        if {[regexp {^\s*(TYPE|DIRECTION|PITCH|OFFSET)\s+([^;]*?)\s*;} $l -> k v]} { set a($k) $v; continue }
        if {![regexp {^\s*END\s+(\S+)} $l -> e] || $e ne $ly} continue
        if {[info exists a(TYPE)] && $a(TYPE) eq "ROUTING" && [info exists a(DIRECTION)] && [info exists a(PITCH)] && [info exists a(OFFSET)]} {
            set i [expr {$a(DIRECTION) eq "VERTICAL" ? 0 : 1}]
            lappend g $ly [list [string tolower $a(DIRECTION)] [lindex $a(PITCH) [expr {min($i, [llength $a(PITCH)] - 1)}]] \
                [lindex $a(OFFSET) [expr {min($i, [llength $a(OFFSET)] - 1)}]]]
        }
        set ly {}
    }
    close $f
    return $g
}
# Track gate (R92; floorplan.tcl), in integer database units of the die frame; <sig> = the block's signal ports.  Error unless
#   (a) every track pattern in the routing direction of a LEF grid layer has the LEF pitch and
#       track start mod pitch = LEF OFFSET (a row-origin-relative phase is wrong where the pitch does not divide the core
#       offset: M8 / M9 at 5.0, where the hub has block pins),
#   (b) every layer of the block's routing range P(LAYERS) has such tracks; every row origin is on the site grid in x
#       (x mod site width = 0) and on the pitch of the lowest horizontal LEF grid layer in y, so (a) is the kit phase
#       against the cells too,
#   (c) the centre line of every signal terminal lies on a track of its layer.
# r91b [M]: tracks at row origin + 0 ran along the cell boundaries (an on-track M2 line crossed 41.6 % of 555,824 cell
# input pins) and beside all 3,138 M2 / M4 / M6 block pins; the router reached both with off-track jogs.
proc qb_track_check {step sig} {
    global P
    set grid [qb_lef_grid]; array set lef $grid
    set u $::QB_DBU; set bad {}
    set rows [get_site_rows]; set xs {}; set ys {}
    foreach_in_collection r $rows {
        lassign [lindex [get_attribute $r bbox] 0] x y
        lappend xs [expr {round($x * $u)}]; lappend ys [expr {round($y * $u)}]
    }
    set o(vertical) [tcl::mathfunc::min {*}$xs]; set o(horizontal) [tcl::mathfunc::min {*}$ys]
    set sw [expr {round([get_attribute [index_collection $rows 0] site_width] * $u)}]
    foreach {hl g} $grid { if {[lindex $g 0] eq "horizontal"} break }
    set hp [expr {round([lindex $g 1] * $u)}]
    foreach x [lsort -unique $xs] { if {$x % $sw} { lappend bad "row x [expr {$x / double($u)}] off the site grid" } }
    foreach y [lsort -unique $ys] { if {$y % $hp} { lappend bad "row y [expr {$y / double($u)}] off the $hl pitch" } }
    set ph {}
    foreach_in_collection t [get_tracks] {
        set ly [get_attribute $t layer_name]; set d [get_attribute $t direction]
        if {![info exists lef($ly)]} { set nolef($ly) 1; continue }
        lassign $lef($ly) ld lp lo
        if {$d ne $ld} continue
        set s [expr {round([get_attribute $t start] * $u)}]; set sp [expr {round([get_attribute $t space] * $u)}]
        set p [expr {round($lp * $u)}]
        set have [expr {$s % $sp}]; set want [expr {round($lo * $u) % $p}]
        lappend trk($ly) [list $s $sp [get_attribute $t number_of_tracks]]
        lappend ph "$ly [string index $d 0] [format %.3f [expr {$have / double($u)}]]/[format %.3f [expr {$want / double($u)}]]"
        if {$sp != $p || $have != $want} { lappend bad "$ly $d tracks: pitch [expr {$sp / double($u)}] phase [expr {$have / double($u)}] vs LEF PITCH $lp OFFSET $lo" }
    }
    set all [get_object_name [get_layers -filter "layer_type==interconnect"]]
    set i0 [lsearch -exact $all [lindex $P(LAYERS) 0]]; set i1 [lsearch -exact $all [lindex $P(LAYERS) 1]]
    if {$i0 < 0 || $i1 < $i0} { error "qb_track_check: routing range $P(LAYERS) not in the tech layers $all" }
    foreach ly [lrange $all $i0 $i1] { if {![info exists trk($ly)]} { lappend bad "$ly: no track on a LEF grid" } }
    set noff 0; set eg {}
    foreach_in_collection t [get_terminals -quiet -of_objects $sig] {
        set ly [get_attribute $t layer.name]
        if {![info exists np($ly)]} { set np($ly) 0 }
        set on 0
        if {[info exists trk($ly)]} {
            set i [expr {[lindex $lef($ly) 0] eq "vertical" ? 0 : 1}]
            lassign [get_attribute $t bbox] p0 p1
            set c2 [expr {round(([lindex $p0 $i] + [lindex $p1 $i]) * $u)}]   ;# twice the centre: no half units
            foreach k $trk($ly) {
                lassign $k s sp n
                set dd [expr {$c2 - 2 * $s}]
                if {$dd >= 0 && $dd % (2 * $sp) == 0 && $dd / (2 * $sp) < $n} { set on 1; break }
            }
        }
        if {$on} { incr np($ly) } else { incr noff; if {$noff <= 2} { lappend eg "[get_object_name $t] $ly [get_attribute $t bbox]" } }
    }
    if {$noff} { lappend bad "$noff signal pins off track, e.g. [join $eg {, }]" }
    set pins {}; foreach ly [lsort [array names np]] { lappend pins "$ly $np($ly)" }
    qb_line "$step tracks [expr {[llength $bad] ? "FAIL" : "ok"}] row_origin [expr {$o(vertical) / double($u)}] [expr {$o(horizontal) / double($u)}] phase/LEF_OFFSET [join $ph {, }]; no LEF grid: [lsort [array names nolef]]; signal pins on track [join $pins {, }], off track $noff; bad [llength $bad] [lrange $bad 0 3]"
    if {[llength $bad]} { error "QB tracks off the kit grid: [lrange $bad 0 3]" }
}
# Placement legality gate (R92; place.tcl after place_opt, cts.tcl after clock_opt): check_legality's own TOTAL, its
# "Two cells overlap." row (movable + application-fixed + user-fixed) and its verdict line.  Before R92 place.tcl logged
# three category rows, never these, and failed on nothing ("0 0 0" in every run).  Unplaced cells are counted here:
# check_legality only warns of them (R92 [M]: "succeeded" on the unplaced floorplan label, LGL-003).  Error on any
# violation, an unplaced cell, a verdict other than succeeded, or an unparsed report (NA); rpt/<step>_legality.rpt.
proc qb_legality {step} {
    redirect -variable lg { check_legality }
    redirect $::R/rpt/${step}_legality.rpt { puts $lg }
    set tot [expr {[regexp {TOTAL\s+(\d+)\s+Violations} $lg -> v] ? $v : "NA"}]
    set ovl [expr {[regexp -line {^\s*(\d+)\s+(\d+)\s+(\d+)\s+Two cells overlap\.} $lg -> a b c] ? $a + $b + $c : "NA"}]
    set ver [expr {[regexp -line {^\s*check_legality for block design \S+ (\w+)} $lg -> v] ? $v : "NA"}]
    set unp [sizeof_collection [get_flat_cells -quiet -filter "physical_status==unplaced"]]
    set r "$step check_legality: total $tot violations, cell overlaps $ovl, unplaced cells $unp, verdict $ver"
    qb_line $r
    if {$tot ne "0" || $ovl ne "0" || $unp || $ver ne "succeeded"} { error "$r (rpt/${step}_legality.rpt)" }
}
# Standard-cell NDM (R92; libs.tcl builds it, init.tcl references it), shared by every block under $QC_BUILD/icc2/ndm.
# Its name carries a key of what it is built from - the md5 of the cell LEF, the tech file, the .db of every sign-off
# corner (the corner table's library set) and libs.tcl, the diode cell libs.tcl marks (site/pnr.tcl QC_PNR_DIODE) and
# the ICC2 release that writes it (sh_product_version; R97) - so a changed input is another NDM: never a silent reuse
# (the name was LEF + DBU only) and never an overwrite under a design library that references the old one.
# The key is of the files' contents only (R106; before, the md5sum output lines, which name each file: libs.tcl is in
# the flow snapshot, so every snapshot of one tree built its own NDM, [M] tau13 27 NDMs, 20 GB).
proc qb_ndm {} {
    set src [list $::QC_PNR_LEF $::QC_TF {*}[lsort -unique [lmap c $::QC_SIGNOFF_CORNERS { qc_db $c }]] $::QBF/icc2/libs.tcl]
    set sums [join [lmap f $src { lindex [exec md5sum $f] 0 }] "\n"]
    set key [string range [exec md5sum << "$sums\ndiode $::QC_PNR_DIODE\nicc2 $::sh_product_version"] 0 7]
    return $::QC_BUILD/icc2/ndm/[file rootname [file tail $::QC_PNR_LEF]]_dbu${::QB_DBU}_$key.ndm
}
