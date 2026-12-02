# IO budget of the column hard block qb_col_blk (results/r5a.md) for the R5b top, as fractions of the period P.
# Delays are relative to the clock at the top-level flops; the top-level tree is balanced with the block's internal
# sinks, so after CTS they are shifted by the clock arrival at those flops: PrimeTime the p50 late arrival Ll (late OCV
# derate on the clock path) and the p50 early arrival Le (early derate) of the block's own register clock pins, measured
# per corner (signoff/pt/io_lat.tcl qb_clk_arrival; R77); ICC2 the same ends through compute_clock_latency (median sink
# latency as the I/O clock latency, derated late / early per check: flow/icc2/common.tcl qb_io_lat), so it applies the
# unshifted budget (Ll = Le = 0 here).  Each check takes the external register's clock arrival that is pessimistic for
# it, as OCV does for an internal path (late launch / early capture for setup, early launch / late capture for hold):
#   input  -max  budget + Ll     (upstream register launches late)       input  -min  Le + Tq (below)
#   output -max  budget - Le     (downstream register captures early)    output -min  0 - Ll (captures late)
#   act    -min  Le + H (R81, PI decision; R108): H = QC_ACT_HOLD_HUB, the act hold budget allocated once, to the act source;
#                the chain's one hold guarantee common/act_chain.tcl qb_act_earliest (act changes no earlier than H after
#                the clock edge, the launching flop's clock -> Q included, so no Tq on top: R108 [S], it was counted twice
#                before).  act is a point-to-point chain of identical columns, each adding its feedthrough, so the
#                earliest act arrival at any column is the source's guaranteed minimum (pf / pw / the other inputs keep
#                Le + Tq)
#   act_o  -min  -(Le + H - U_hold) (R78/R79/R81, PI decisions; R108): act_o[b] drives the next, identical column's act[b],
#                whose hold checks assume act changes no earlier than Le + H (its input -min); act_o's hold contract is
#                that same guarantee at a driving port, common/act_chain.tcl qb_act_out_min (as the act source's act
#                output; no capture flop with zero hold at the port exists): minus the hold uncertainty U_hold (R79, PI
#                decision: charged once, at the next column's act capture flop; see qb5_act_o_min).  Hold slack act ->
#                act_o = feedthrough min delay by construction.  The value is relative to the
#                port's capture clock: PrimeTime's port clock has no latency (capture 0), ICC2's compute_clock_latency
#                I/O latency is late-derated in a hold check (R77 [M] r77 func_ff capture 0.34 vs launch 0.31 ns), so ICC2
#                passes that capture latency Lc and gets Lc - (Le + H - U_hold) (qb5_act_o_min_icc2).  (R78 [M]:
#                -network_latency_included instead removed the capture latency from the act_o -max checks too: cts
#                act -> act_o setup -0.64 ns on all 4608 bits.)
#   act (west, 16 x 288)   max 0.61 P: the act source's launch + wire QB_ACT_LAUNCH (0.12 P, R132; common/act_chain.tcl
#                          qb_act_launch, = the act source's own output budget) + 7 upstream feedthroughs (7 x QB5_ACT_FT
#                          0.07 P) = column 7
#   act_o (east)           output 0.32 P - U = P - 0.61 P - 0.07 P - U: feedthrough act -> act_o <= QB5_ACT_FT 0.07 P per column
#                          (U = setup uncertainty QC_UNC_SETUP 0.25 ns, counted once on the top-level flop -> flop path)
#   north inputs           cd / ctl / t2 (codes, item controls, T2): 0.30 P
#   south inputs           pf / pw / p_ld / w_ld (parameter loads), s_rd / w_r (stream reads), f_vld / f_src / f_sh /
#                          w_vld / w_sh (PPU controls): QB5_SOUTH_IN (default 0.20 P, as the column / slice runs)
#   rst_n                  QB_RST_IN (0.50 P; R132, PI decision): a clocked data input of every block budget (this one, the
#                          regression block's, the act source's), released synchronously by one chip-level reset
#                          synchroniser; -min the data inputs' Le + Tq (below); qb5_rst_check
#   south outputs          f_y / f_b / w_y / w_b / *_vld_o (lane results), b2 / b2_vld: 0.25 P
#   min (hold) input delay Tq on every input (R77; was 0.05 P, which grew with the period: 0.325 ns at the 6.5 ns sign-off
#                          vs 0.25 in P&R): the earliest an input can change after its launching clock edge is the
#                          fastest clock -> Q of any library flip-flop at that corner (common/lib_tcq.py: smallest
#                          cell_rise / cell_fall entry of every non-dont_use flop's clock -> Q arc, i.e. at the lowest
#                          characterised slew and load), x the early OCV derate, with zero wire / logic after it: a lower
#                          bound for every input whatever drives it (column 0 act from a near flop, the north / south
#                          inputs from hub registers, act of column c > 0 through c feedthroughs that only add delay),
#                          independent of the period, the same in ICC2 and PrimeTime (common/lib_cells.tcl qb_lib_tcq;
#                          after CTS + Le, in ICC2 through compute_clock_latency);
#                          output min 0
#   act_o load             qb5_io_load act_o: column c's act_o[b] drives column c+1's act[b] (abutment: same bit, same y, an
#                          identical block), so act_o[b] gets the capacitance of this block's own act[b] net, per bit
#                          (pins + wire of the current timing state).  Per bit, not the max over the bits: the load of
#                          bit b is exactly that of the same net in the next column (R63 [M] ss ETM act pins p50 0.037,
#                          max 0.088 pF), so the max would over-load most of the 4608 feedthroughs ~2x.  It replaces the
#                          common 4 x INVD4 (constraints.sdc, 0.0187 pF), which is not what an abutted act_o drives.
#   act driving cell       column c's act[b] is driven by column c-1's act_o[b] feedthrough buffer.  R68 (PI decision):
#                          the 4608 feedthroughs are one fixed lib cell QB5_FT, sized and dont_touch in ICC2 init
#                          (flow/icc2/init.tcl P(FEEDTHRU_CELL)) and dont_touch in PrimeTime (qb5_ft_cells), so act[*]
#                          gets exactly that cell as its driving cell (a line of qb5_io_lines, every corner, P&R and
#                          sign-off alike) and ICC2 closes act -> act_o itself (R67: ICC2 resized the per-bit drivers
#                          after reading them, PT needed 4 setup ECO rounds).  Size: the smallest BUFFD* that meets the
#                          0.07 P feedthrough budget at the worst setup corner with the per-bit act_o load (results/r68.md).
#                          That driving cell without input slew is the pre-layout estimate only (ICC2 init / place).
#   act drive model        R138 (PI decision; replaces R71's measured input transitions without a driving cell and R135's
#                          transition window, PrimeTime's crosstalk then saw each act port as a default strong driver,
#                          TIM-210): act[b] of column c is driven by the abutted act_o[b] feedthrough of column c-1, an
#                          identical block, so by this block's own act_o[b] QB5_FT through its own act_o[b] wire: per bit
#                          -max that driving cell with QB_ACT_TRAN_HI x its own input slew and port load QB_ACT_LOAD_HI x
#                          the own act_o[b] wire capacitance, -min QB_ACT_TRAN_LO x its input slew and no port load
#                          (common/act_chain.tcl qb_act_drive_bounds), and per bit / edge / min-max input delay = the
#                          budget - the measured drive delay, since the upstream cell's delay into this act net is part of
#                          the upstream column's act -> act_o path, which the act input -max (qb_act_in_max) already
#                          counts (R71 [M] r68: the bare driving cell counted it twice).  The chain drive model below
#                          (qb5_io_drv_*), PrimeTime (sign-off, DMSA ECO: col_blk.tcl, its fixed point) and ICC2 from CTS
#                          on (qb_io_load, P(IO_DRV)) alike; the act source is held to it (qb_act_in_judge).
# (QC_UNC_SETUP / QC_UNC_HOLD / QB5_SOUTH_IN / QB_RST_IN: common/limits.txt through qb_limit, R99; the act chain's QC_ACT_HOLD_HUB /
# QB_ACT_LAUNCH through common/act_chain.tcl, R107)
source [file join [file dirname [file normalize [info script]]] .. .. common act_chain.tcl]
set ::QB5_FT {BUFFD4 Z}
# act feedthrough budget per column (fraction of P) and the columns upstream of the last one
set ::QB5_ACT_FT 0.07
set ::QB5_ACT_UPSTREAM 7
# the act input -max shift of a column at period per (common/act_chain.tcl qb_act_in_max): the late clock arrival Ll at the
# external registers + the upstream feedthroughs (qb_act_chain_check below, signoff/pt/col_blk.tcl feedthrough_delay)
proc qb5_act_smax {per Ll} { expr {$Ll + $::QB5_ACT_UPSTREAM * $::QB5_ACT_FT * $per} }
proc qb5_budget {} {
    # opt-in: a block that reuses these procs sets its own class table ::QB5_BUDGET before sourcing (blocks/rgr/io_budget.tcl)
    if {[info exists ::QB5_BUDGET]} { return $::QB5_BUDGET }
    set si [qb_limit QB5_SOUTH_IN]
    set ri [qb_limit QB_RST_IN]
    set ai [expr {[qb_act_launch] + $::QB5_ACT_UPSTREAM * $::QB5_ACT_FT}]
    set ao [expr {1.0 - $ai - $::QB5_ACT_FT}]
    return [subst -nocommands {
        in  {act[*]}                                   $ai
        in  {cd[*] ctl[*] t2[*]}                       0.30
        in  {pf[*] pw[*] p_ld w_ld s_rd[*] w_r[*] f_vld f_src f_sh w_vld w_sh} $si
        in  {rst_n}                                    $ri
        out {act_o[*]}                                 $ao
        out {f_y[*] f_b[*] w_y[*] w_b[*] f_vld_o w_vld_o b2[*] b2_vld} 0.25
    }]
}
# SDC lines of the budget at period per for one corner: clock arrivals Ll (late) / Le (early) at the external registers
# (0 for ideal clocks), Tq = the corner's fastest library clock -> Q (common/lib_cells.tcl qb_lib_tcq, ns, before derate),
# + the act driving cell QB5_FT
# hold contract of the IO min delays (R78): earliest change of an IO signal after the clock edge = early clock arrival Le +
# the fastest library clock -> Q Tq x the early OCV derate = every input's -min but act (act / act_o: the act chain's
# guarantee, common/act_chain.tcl, R108)
proc qb5_hold_min {Le Tq} { expr {$Le + $Tq * $::QB_DERATE_EARLY} }
# hold uncertainty U_hold of the SDC: the variable common/constraints.sdc reads (QC_UNC_HOLD, PrimeTime) and DC wrote
# into the SDC ICC2 reads (flow/icc2/init.tcl qb_sdc checks the two agree)
proc qb5_unc_hold {} { qb_limit QC_UNC_HOLD }
# act_o -min (R79, PI decision): hold uncertainty is charged ONCE, at the real capture register.  act -> act_o is a
# port-to-port budget path with no capture flop in this block; the next column charges U_hold at its own act capture
# flop.  The timer adds U_hold to every hold check at the act_o port, so the contract hands it back: act_o -min =
# U_hold - (Le + H) (common/act_chain.tcl qb_act_out_min, + Lc in ICC2, header), i.e. hold slack act -> act_o = the
# feedthrough min delay, without a second U_hold.  No new constant, no margin; one place for ICC2 and PrimeTime.
# act input -min (R81, PI decision; R108, header): the chain's one guarantee qb_act_earliest Le = Le + H.  The budget is a
# property of the act SOURCE, not of each column: every column sees the source's minimum arrival plus its upstream
# feedthroughs, which only add delay.
proc qb5_act_o_min {Le {Lc 0.0}} { expr {$Lc + [qb_act_out_min $Le]} }
# (pats: the act driver's output class, act_o[*] of a column, act[*] of the act source blocks/act/io_budget.tcl)
proc qb5_act_o_min_line {Le {Lc 0.0} {pats {act_o[*]}}} {
    format "set_output_delay -min %.4f -clock qb_clk \[get_ports {%s}\]" [qb5_act_o_min $Le $Lc] $pats
}
# rst_n (R132, PI decision; header): every block budget has the input class {rst_n}, -max QB_RST_IN x P + the input -max
# shift, -min the data inputs' one (qb5_hold_min; the act DC's own lines: 0.05 P + L, blocks/act/io_budget.tcl).
#   qb5_rst_exceptions <sdc text>   the lines of a timing exception (set_false_path, set_multicycle_path, set_max_delay,
#                  set_min_delay, set_disable_timing) that name rst_n; ICC2 (icc2/init.tcl qb_sdc: the DC SDC) and PrimeTime
#                  (signoff/pt/blk.tcl: its QC_SDC) fail on any (before R132 constraints.sdc false-pathed rst_n)
#   qb5_rst_check <lines> <max> <min>   error unless the SDC <lines> of a budget have no such exception and exactly one
#                  -max and one -min set_input_delay on rst_n, of these values (to the lines' 0.1 ps); returns a record
proc qb5_rst_exceptions {text} {
    regexp -all -inline -line {^\s*set_(?:false_path|multicycle_path|max_delay|min_delay|disable_timing)\M.*\mrst_n\M.*$} $text
}
proc qb5_rst_check {lines mx mn} {
    set x [qb5_rst_exceptions $lines]
    if {[llength $x]} { error "qb5_rst_check: [llength $x] timing exception(s) on rst_n: [lindex $x 0]" }
    set got {}
    foreach m {max min} w [list $mx $mn] {
        set v [regexp -all -inline -line [format {^set_input_delay -%s (\S+) -clock qb_clk \[get_ports \{rst_n\}\]$} $m] $lines]
        if {[llength $v] != 2} { error "qb5_rst_check: [expr {[llength $v] / 2}] 'set_input_delay -$m ... rst_n' lines (want 1)" }
        set v [lindex $v 1]
        if {![string is double -strict $v] || abs($v - $w) > 5.1e-5} { error "qb5_rst_check: rst_n set_input_delay -$m $v != [format %.4f $w] (QB_RST_IN [qb_limit QB_RST_IN] P)" }
        lappend got $v
    }
    return "rst_n -max [lindex $got 0] -min [lindex $got 1] (QB_RST_IN [qb_limit QB_RST_IN] P)"
}
# qb5_has <d> <pats>: 1 when the budget has the class <d> (in / out) <pats>
proc qb5_has {d pats} {
    foreach {cd cp mx} [qb5_budget] { if {$cd eq $d && $cp eq $pats} { return 1 } }
    return 0
}
# an act chain driver class (common/act_chain.tcl): a column's act_o[*] or the act source's act[*] output (opt-in by the
# budget, blocks/act/io_budget.tcl): U counted on its -max, the chain's guarantee qb_act_out_min Le as its -min
proc qb5_act_drv {d pats} { expr {$d eq "out" && $pats in {{act_o[*]} {act[*]}}} }
proc qb5_io_lines {per Ll Le Tq} {
    set out {}
    set U [qb_limit QC_UNC_SETUP]
    set inmin [qb5_hold_min $Le $Tq]
    foreach {d pats mx} [qb5_budget] {
        set su [expr {[qb5_act_drv $d $pats] ? $U : 0.0}]
        if {$d eq "in"} {
            lappend out [format "set_input_delay -max %.4f -clock qb_clk \[get_ports {%s}\]" [expr {$mx * $per + $Ll}] $pats]
            # (R81 / R108: act gets the chain's hold guarantee, qb_act_earliest; every other input the generic bound)
            set mn [expr {$pats eq {act[*]} ? [qb_act_earliest $Le] : $inmin}]
            lappend out [format "set_input_delay -min %.4f -clock qb_clk \[get_ports {%s}\]" $mn $pats]
        } else {
            lappend out [format "set_output_delay -max %.4f -clock qb_clk \[get_ports {%s}\]" [expr {$mx * $per - $Le - $su}] $pats]
            lappend out [expr {[qb5_act_drv $d $pats] ? [qb5_act_o_min_line $Le 0.0 $pats] :
                [format "set_output_delay -min %.4f -clock qb_clk \[get_ports {%s}\]" [expr {-$Ll}] $pats]}]
        }
    }
    # (the act driving cell only where the budget has the act input class: every column; not a ::QB5_BUDGET block without it)
    # (and the act chain contract check, R107: act -max = the source's launch + the upstream feedthroughs, -min = the
    # chain's hold guarantee at this block's clock edge Le, R108)
    if {[qb5_has in {act[*]}]} {
        lappend out "set_driving_cell -lib_cell [lindex $::QB5_FT 0] -pin [lindex $::QB5_FT 1] \[get_ports {act\[*\]}\]"
        qb_act_chain_check col [join $out "\n"] $per [qb5_act_smax $per $Ll] $Le
    }
    # the act source (act[*] an output class, blocks/act/io_budget.tcl): its end of the contract, -max shifted by -Le as
    # every output here, its clock edge E = Le
    if {[qb5_has out {act[*]}]} { qb_act_chain_check src [join $out "\n"] $per [expr {-$Le}] $Le }
    # rst_n, every block (R132)
    qb5_rst_check [join $out "\n"] [expr {[qb_limit QB_RST_IN] * $per + $Ll}] $inmin
    return [join $out "\n"]
}
proc qb5_io_apply {per Ll Le Tq} { foreach l [split [qb5_io_lines $per $Ll $Le $Tq] "\n"] { uplevel #0 $l } }
# ICC2 (flow/icc2/common.tcl qb_io_lat, P(IO_MIN) = {measure apply}, after compute_clock_latency): qb5_act_o_lat_icc2
# measures Le / Lc = the current scenario's launch / capture clock network delay of the min path act[0] -> act_o[0]
# (early / late-derated I/O latency; -scenarios: without it ICC2 reports the worst path over all scenarios, R78 [M]: Le
# 0.340 in every scenario); qb5_act_o_min_icc2 <Le Lc> sets act_o -min.  Every scenario is measured before the
# first set (a set_output_delay invalidates the timing: R78 [M] measure / set alternating took ~3 min per scenario).
# -significant_digits 6 (R92): at the report's default 2 the 0.1-ps act_o -min line was built from latencies rounded to
# 10 ps (r91b [M]: ICC2's act_o hold contract -9.0 .. +4.8 ps off PrimeTime's on 4,608 ports)
proc qb5_act_o_lat_icc2 {} {
    redirect -variable r { report_timing -nosplit -significant_digits 6 -delay_type min -scenarios [current_scenario] -from [get_ports {act[0]}] -to [get_ports {act_o[0]}] }
    set v [lmap {- x} [regexp -all -inline -line {^\s*clock network delay \((?:ideal|propagated)\)\s+(-?[0-9.]+)} $r] { set x }]
    if {[llength $v] != 2} { error "qb5_act_o_lat_icc2: [llength $v] clock network delays on act\[0\] -> act_o\[0\] in [get_object_name [current_scenario]]" }
    return $v
}
proc qb5_act_o_min_icc2 {lat} {
    lassign $lat Le Lc
    uplevel #0 [qb5_act_o_min_line $Le $Lc]
    return [format "Le %.4f Lc %.4f H %.3f U_hold %.3f act_o -min %.4f" $Le $Lc [qb_act_hold] [qb5_unc_hold] [qb5_act_o_min $Le $Lc]]
}
# Per-bit IO of an abutted chain of identical blocks (out[b] of one drives in[b] of the next; the column: act_o -> act,
# the regression block: y_o -> x, blocks/rgr/io_budget.tcl; R109: generic, was act / act_o only).  Load: out[b] =
# capacitance of the own in[b] net.  qb5_io_caps <in> <capof>: {b cap ...} of every <in>[b], capof = command prefix
# called with the port, returning that net's capacitance in the tool's current timing state; qb5_io_load <out> <caps>:
# set_load of each <out>[b].  Separate, because a set_load invalidates the timing (ICC2 also clears the net parasitics,
# TIM-123: R64 [M] reading on after it gave empty / 0 caps), so every corner is measured before the first set_load
# (PrimeTime signoff/pt/col_blk.tcl, ICC2 flow/icc2 qb_io_load).  ICC2 applies set_load to the current corner and
# set_input_transition / set_driving_cell to the current scenario (man; R109 [M] tau14 rgr route label, set in func_ss / ff / tt, read back
# 0.011 / 0.022 / 0.033 pF and 0.101 / 0.202 / 0.303 ns there, func_wcl unchanged): per scenario here, one per corner.
proc qb5_io_caps {in capof} {
    set ld {}
    foreach_in_collection p [get_ports "$in\[*\]"] {
        regexp {\[(\d+)\]$} [get_object_name $p] -> b
        set c [{*}$capof $p]
        if {![string is double -strict $c] || $c <= 0} { error "qb5_io_caps: no capacitance on [get_object_name $p] ($c)" }
        lappend ld $b $c
    }
    if {![llength $ld]} { error "qb5_io_caps: no port $in\[*\]" }
    return $ld
}
proc qb5_io_load {out ld} {
    set v {}
    foreach {b c} $ld { set_load $c [get_ports "$out\[$b\]"]; lappend v $c }
    set v [lsort -real $v]; set n [llength $v]
    puts [format "QB5_IO_LOAD %d %s ports, per-bit load = own input net: min %.4f p50 %.4f max %.4f pF" $n $out \
        [lindex $v 0] [lindex $v [expr {$n / 2}]] [lindex $v end]]
}
# the feedthrough buffers (ICC2 init sized them to QB5_FT, flow/icc2/init.tcl): the one leaf driver of every act_o[b]
# net, each a QB5_FT cell (error otherwise); PrimeTime (signoff/pt/col_blk.tcl) checks and dont_touches them
proc qb5_ft_cells {} {
    set d [get_pins -quiet -leaf -of_objects [get_nets -of_objects [get_ports {act_o[*]}]] -filter "direction==out"]
    set c [get_cells -of_objects $d]
    set n [sizeof_collection [get_ports {act_o[*]}]]
    if {[sizeof_collection $d] != $n || [sizeof_collection $c] != $n} { error "qb5_ft_cells: [sizeof_collection $d] drivers / [sizeof_collection $c] cells for $n act_o ports" }
    set bad [filter_collection $c "ref_name != [lindex $::QB5_FT 0]"]
    if {[sizeof_collection $bad]} { error "qb5_ft_cells: [sizeof_collection $bad] feedthroughs not [lindex $::QB5_FT 0], e.g. [get_object_name [index_collection $bad 0]] [get_attribute [index_collection $bad 0] ref_name]" }
    return $c
}
# Chain drive model (R138, PI decision; replaces the R71 / R135 port input transitions without a driving cell and the R92
# separate act noise state).  in[b] of a block in an abutted chain of identical blocks is driven by the upstream block's
# out[b] driver = this block's own out[b] driver, through that block's out[b] wire (the column: act[b] <- the upstream
# column's act_o[b] feedthrough QB5_FT; column 0: the act source's QB5_FT port buffers, synth/act_dc_hook.tcl, held to
# this model by common/act_chain.tcl qb_act_in_judge; the regression block: x[b] <- the own y_o[b] driver).  ONE port state
# for timing, SI and noise in PrimeTime (sign-off, DMSA ECO) and ICC2 (from CTS on, flow/icc2/common.tcl qb_io_load): a
# port without driving cell is a default strong driver in crosstalk analysis (TIM-210; R138 [M] col r137 / r136: act-net
# setup delta 3-4x overstated, hold delta 3-4x understated).  Per bit:
#   -max  driving cell = the own out[b] driver's lib cell / output pin, -input_transition per edge = HI x the measured
#         max slew at that driver's input pin; port load = CF x the own out[b] net's wire capacitance
#   -min  the same cell, -input_transition = LO x the driver input pin's min slew; port load 0
#   input delay per bit / edge / min-max = the budget's minus the timer's measured drive delay of that port (port point
#         arrival of a path from it), so the port arrival is exactly the budget (R71: the upstream block's out[b] path,
#         which the budget counts, already contains the drive delay).  Gate: |port arrival - budget| > QB5_DRV_CANCEL ns
#         in any bit / edge / min-max is an error.
# Bounds {LO HI CF}: {1 1 1} by default (the regression block's x); the column's act: the act chain's knobs
# (common/act_chain.tcl qb_act_drive_bounds).  The model's driver slews are a fixed point (the own driver's input slew
# depends on this port's model through the in -> out path): PrimeTime iterates to it (qb5_io_drv_fix), ICC2 applies two
# rounds and logs the residual.
#   qb5_io_drv <out>      {b {cell pin rise_max fall_max rise_min fall_min wire_cap from_pin} ...}: per <out>[b] its one
#                         leaf driver (lib cell, output pin) and its input pin (qb5_drv_in_pick), that pin's slews, the
#                         <out>[b] net's wire capacitance (pF) in the tool's current timing state and the input pin's lib
#                         pin name (the driving cell's -from_pin: the arc is never the tool's choice)
#   qb5_drv_cell_args <v> <lo> <hi>  {max <args> min <args>}: the set_driving_cell options of record entry <v>
#   qb5_io_drv_diff <m0> <m1>  the largest change of a slew / capacitance (error if a driver cell changed)
#   qb5_io_drv_apply <in> <m> [<bounds>]  the model on every <in>[b] (ICC2: the current scenario / corner)
#   qb5_io_drv_budget <in>  {max min} input delay of the budget class with <in>[*] (qb5_class_in_delays) in force (PrimeTime: blk.tcl's period /
#                         clock arrivals; ICC2: the session's qb_clk period, = QB_PNR_PERIOD (qb5_pnr_per), the current scenario's corner, as init.tcl applied it)
#   qb5_io_drv_delays <in> <to>  {<edge><type> {b {input_delay drive_delay} ...} ...} per edge (rise / fall) and check type
#                         (max / min, ICC2: those active in the current scenario) from one path per bit: -to <to>[*] (one path
#                         per bit, the column's act -> act_o), or with <to> empty one -from query per port
#   qb5_io_drv_set <in> <delays> <bud>  set_input_delay per bit / edge / type = budget - drive delay
#   qb5_io_drv_resid <delays> <bud>  max |input delay + drive delay - budget| (ns)
#   qb5_io_drv_fix <in> <out> <to> [<bounds>]  PrimeTime: model to its fixed point (QB5_TRAN_TOL ns, QB5_TRAN_ROUNDS
#                         rounds), then the cancellation, re-measured and gated; returns {fixed-point residual,
#                         cancellation residual}; the applied model stays in ::QB5_IO_DRV(<in>) (the act-input record)
set ::QB5_TRAN_TOL 0.001
set ::QB5_TRAN_ROUNDS 4
set ::QB5_DRV_CANCEL 1e-5
# (the tool: ICC2's leaf cells have PG pins, PrimeTime's netlist none)
proc qb5_icc2 {} { expr {[info exists ::synopsys_program_name] && $::synopsys_program_name eq "icc2_shell"} }
proc qb5_sig_in {} { expr {[qb5_icc2] ? "direction==in && port_type==signal" : "direction==in"} }
# qb5_drv_in_pick <drv> <seq> <pins>: the driver input pin whose slew the model takes, of the driver cell's signal input
# pins <pins> = {{name is_clock_pin} ...} (<seq>: the cell is sequential): the one signal input; of a sequential cell
# its one clock pin (the CP -> Q arc sets the output edge; R138 [M] r138t rgr: y_o[b] driven by DFQD1 Q, signal inputs
# D and CP); an error otherwise (a combinational driver with more than one signal input)
proc qb5_drv_in_pick {drv seq pins} {
    if {[llength $pins] == 1} { return [lindex $pins 0 0] }
    set ck [lmap q $pins { expr {[string is true -strict [lindex $q 1]] ? [lindex $q 0] : [continue]} }]
    if {[string is true -strict $seq] && [llength $ck] == 1} { return [lindex $ck 0] }
    error "qb5_drv_in_pick: driver $drv ([expr {[string is true -strict $seq] ? "sequential, [llength $ck] clock pins" : "combinational"}]) has [llength $pins] signal input pins {[lmap q $pins {lindex $q 0}]} (want 1, or one clock pin of a sequential cell)"
}
proc qb5_io_drv {out} {
    set m {}
    foreach_in_collection p [get_ports "$out\[*\]"] {
        regexp {\[(\d+)\]$} [get_object_name $p] -> b
        set n [get_nets -of_objects $p]
        set d [get_pins -quiet -leaf -of_objects $n -filter "direction==out"]
        set cw [get_attribute -quiet $n wire_capacitance_max]
        if {[sizeof_collection $d] != 1 || ![string is double -strict $cw] || $cw <= 0} {
            error "qb5_io_drv: [get_object_name $p]: [sizeof_collection $d] leaf drivers, wire capacitance '$cw' (want 1, > 0)"
        }
        set c [get_cells -of_objects $d]
        set pins {}
        foreach_in_collection q [get_pins -quiet -of_objects $c -filter [qb5_sig_in]] { lappend pins [list [get_object_name $q] [get_attribute -quiet $q is_clock_pin]] }
        set fi [get_pins [qb5_drv_in_pick [get_object_name $c] [get_attribute -quiet $c is_sequential] $pins]]
        set t {}
        foreach a {actual_rise_transition_max actual_fall_transition_max actual_rise_transition_min actual_fall_transition_min} {
            set x [get_attribute -quiet $fi $a]
            if {![string is double -strict $x] || $x <= 0} { error "qb5_io_drv: no $a on [get_object_name $fi] ($x)" }
            lappend t $x
        }
        lappend m $b [list [get_attribute $c ref_name] [lindex [split [get_object_name $d] /] end] {*}$t $cw [lindex [split [get_object_name $fi] /] end]]
    }
    if {![llength $m]} { error "qb5_io_drv: no port $out\[*\]" }
    return $m
}
proc qb5_io_drv_diff {m0 m1} {
    set d 0.0
    foreach {b x} $m0 {b1 y} $m1 {
        set ix [list {*}[lrange $x 0 1] [lindex $x 7]]; set iy [list {*}[lrange $y 0 1] [lindex $y 7]]
        if {$b ne $b1 || $ix ne $iy} { error "qb5_io_drv_diff: bit $b driver [join $ix /] -> bit $b1 [join $iy /]" }
        foreach u [lrange $x 2 6] w [lrange $y 2 6] { set d [expr {max($d, abs($u - $w))}] }
    }
    return $d
}
proc qb5_drv_cell_args {v lo hi} {
    lassign $v cell pin rM fM rm fm cw from
    if {$from eq ""} { error "qb5_drv_cell_args: record entry without a from pin: $v" }
    set a [list -lib_cell $cell -from_pin $from -pin $pin]
    list max [concat $a [list -input_transition_rise [expr {$hi * $rM}] -input_transition_fall [expr {$hi * $fM}] -no_design_rule]] \
         min [concat $a [list -input_transition_rise [expr {$lo * $rm}] -input_transition_fall [expr {$lo * $fm}] -no_design_rule]]
}
proc qb5_io_drv_apply {in m {bounds {1 1 1}}} {
    lassign $bounds lo hi cf
    remove_driving_cell [get_ports "$in\[*\]"]
    set cs {}; set ws {}
    foreach {b v} $m {
        lassign $v cell - - - - - cw
        set p [get_ports "$in\[$b\]"]
        dict for {dt a} [qb5_drv_cell_args $v $lo $hi] { set_driving_cell -$dt {*}$a $p }
        set_load -max [expr {$cf * $cw}] $p
        set_load -min 0.0 $p
        dict incr cs $cell; lappend ws [expr {$cf * $cw}]
    }
    set ::QB5_IO_DRV($in) [list $bounds $m]
    set ws [lsort -real $ws]; set n [llength $ws]
    puts [format "QB5_IO_DRV %d %s ports driven by the own %s driver {%s} (input slew max %s x / min %s x the driver's own), port load -max %s x own wire min %.4f p50 %.4f max %.4f pF, -min 0" \
        $n $in [string map {_o ""} $in] $cs $hi $lo $cf [lindex $ws 0] [lindex $ws [expr {$n / 2}]] [lindex $ws end]]
}
# qb5_pnr_per <sess> <env>: the P&R period of the budget = the session's qb_clk period <sess> (ICC2: the SDC create_clock
# init applied, flow/icc2/init.tcl qb_sdc); an error unless it is one number equal to QB_PNR_PERIOD <env> (to 1e-9 ns;
# R138 R1: the budget took the env value, so the cancellation gate compared the period source with itself)
proc qb5_pnr_per {sess env} {
    if {[llength $sess] != 1 || ![string is double -strict $sess] || ![string is double -strict $env] || abs($sess - $env) > 1e-9} {
        error "qb5_pnr_per: session qb_clk period '$sess' != QB_PNR_PERIOD '$env'"
    }
    return $sess
}
proc qb5_io_drv_budget {in} {
    if {[qb5_icc2]} {
        if {![regexp {^func_(.+)$} [get_object_name [current_scenario]] -> c]} { error "qb5_io_drv_budget: scenario [get_object_name [current_scenario]] is not func_<corner>" }
        set per [qb5_pnr_per [lsort -unique [get_attribute [get_clocks qb_clk] period]] [expr {[info exists ::env(QB_PNR_PERIOD)] ? $::env(QB_PNR_PERIOD) : ""}]]
        set l [qb5_io_lines $per 0.0 0.0 [qb_lib_tcq $c]]
    } else {
        set l [qb5_io_lines $::per $::L $::Le $::Tq]
    }
    qb5_class_in_delays $l $in
}
# qb5_class_in_delays <lines> <in>: {max min} input delay of the budget class whose port patterns include <in>[*] (the
# column's class {act[*]}, the regression block's {x[*] m[*] ...}: R138 [M] r138x cts, matching the class {x[*]} alone
# found no line), from the SDC <lines> of qb5_io_lines; an error unless exactly one -max and one -min line
proc qb5_class_in_delays {lines in} {
    set bud {}
    foreach m {max min} {
        set v {}
        foreach {- x pats} [regexp -all -inline -line [format {^set_input_delay -%s (\S+) -clock qb_clk \[get_ports \{([^\}]*)\}\]$} $m] $lines] {
            if {"$in\[*\]" in $pats} { lappend v $x }
        }
        if {[llength $v] != 1} { error "qb5_class_in_delays: [llength $v] 'set_input_delay -$m ... $in\[*\]' budget lines (want 1)" }
        lappend bud [lindex $v 0]
    }
    return $bud
}
# the check types timed in the current state: ICC2 those active in the current scenario (a hold-only scenario has no max
# paths), PrimeTime both
proc qb5_io_drv_types {} {
    if {![qb5_icc2]} { return {max min} }
    set s [current_scenario]
    concat [expr {[get_attribute $s setup] ? "max" : ""}] [expr {[get_attribute $s hold] ? "min" : ""}]
}
# {input delay, drive delay} of a path's startpoint port: PrimeTime's point arrival of the port is the drive delay alone
# ([M] R138 rgr wcl x[0]: 0.0161 ns with a BUFFD4 driving cell, input delay 0.8736 separate); ICC2's is the path's
# arrival there, clock edge + I/O clock latency + input delay + drive delay ([M] R138 rgr route func_wcl x[0]: 0.890004 =
# 0.123923 + 0.75 + 0.016081, the report's "x[0] (in)" increment)
proc qb5_io_drv_path {q} {
    set a0 [get_attribute [index_collection [get_attribute $q points] 0] arrival]
    if {![qb5_icc2]} { return [list [get_attribute $q startpoint_input_delay_value] $a0] }
    set ext [get_attribute $q input_delay]
    list $ext [expr {$a0 - $ext - [get_attribute $q startpoint_clock_latency] - [get_attribute $q startpoint_clock_open_edge_value]}]
}
proc qb5_io_drv_delays {in to} {
    set P [get_ports "$in\[*\]"]; set n [sizeof_collection $P]
    set sc [expr {[qb5_icc2] ? [list -scenarios [current_scenario]] : {}}]
    set r {}
    foreach dt [qb5_io_drv_types] {
        foreach e {rise fall} {
            if {$to ne ""} {
                set ps [get_timing_paths -delay_type $dt -${e}_from $P -to [get_ports "$to\[*\]"] -max_paths [expr {2 * $n}] -nworst 1 -slack_lesser_than 1e9 {*}$sc]
            } else {
                unset -nocomplain ps
                foreach_in_collection p $P { append_to_collection ps [get_timing_paths -delay_type $dt -${e}_from $p -max_paths 1 {*}$sc] }
            }
            set x {}
            foreach_in_collection q $ps {
                set sp [get_object_name [get_attribute $q startpoint]]
                if {![regexp [format {^%s\[(\d+)\]$} $in] $sp -> b] || [dict exists $x $b]} { error "qb5_io_drv_delays: $e $dt path startpoint $sp (not a new $in\[b\])" }
                dict set x $b [qb5_io_drv_path $q]
            }
            if {[dict size $x] != $n} { error "qb5_io_drv_delays: $e $dt paths from [dict size $x] of $n $in ports" }
            dict set r $e$dt $x
        }
    }
    return $r
}
proc qb5_io_drv_set {in dl bud} {
    dict for {k x} $dl {
        regexp {^(rise|fall)(max|min)$} $k -> e dt
        set B [lindex $bud [expr {$dt eq "max" ? 0 : 1}]]
        dict for {b v} $x { set_input_delay -$dt -$e [expr {$B - [lindex $v 1]}] -clock qb_clk [get_ports "$in\[$b\]"] }
    }
}
proc qb5_io_drv_resid {dl bud} {
    set m 0.0
    dict for {k x} $dl {
        set B [lindex $bud [expr {[string match *max $k] ? 0 : 1}]]
        dict for {b v} $x { set m [expr {max($m, abs([lindex $v 0] + [lindex $v 1] - $B))}] }
    }
    return $m
}
# qb5_io_drv_gate <in> <res>: error when the cancellation residual exceeds QB5_DRV_CANCEL
proc qb5_io_drv_gate {in res} {
    if {$res > $::QB5_DRV_CANCEL} { error [format "qb5_io_drv: %s port arrival - budget residual %.6f ns > %g ns (drive delay not cancelled)" $in $res $::QB5_DRV_CANCEL] }
}
proc qb5_io_drv_fix {in out to {bounds {1 1 1}}} {
    set m [qb5_io_drv $out]
    for {set i 1} {$i <= $::QB5_TRAN_ROUNDS} {incr i} {
        qb5_io_drv_apply $in $m $bounds
        update_timing
        set m1 [qb5_io_drv $out]
        set d [qb5_io_drv_diff $m $m1]
        puts [format "QB5_IO_DRV_FIX $in round %d residual %.5f ns" $i $d]
        if {$d <= $::QB5_TRAN_TOL} break
        set m $m1
    }
    if {$d > $::QB5_TRAN_TOL} { error "qb5_io_drv_fix: $out driver slews still move by [format %.5f $d] ns after $::QB5_TRAN_ROUNDS rounds" }
    set bud [qb5_io_drv_budget $in]
    qb5_io_drv_set $in [qb5_io_drv_delays $in $to] $bud
    update_timing
    set res [qb5_io_drv_resid [qb5_io_drv_delays $in $to] $bud]
    puts [format "QB5_IO_DRV_CANCEL $in budget -max %.4f -min %.4f residual %.6f ns" {*}$bud $res]
    qb5_io_drv_gate $in $res
    return [list $d $res]
}
