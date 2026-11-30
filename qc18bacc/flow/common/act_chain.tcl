# The act chain contract (R107): act source (the act-supply block qb_act2_blk, blocks/act/io_budget.tcl) -> column 0 ->
# act_o -> column 1 -> ... -> column 7 (blocks/col/io_budget.tcl).  Both ends read their act budget from here and only
# from here: the values are sign-off limits of common/limits.txt (qb_limit; an environment override fails the verdict's
# limits gate), and each end's IO budget checks its own act lines against the contract (qb_act_chain_check), so the two
# ends cannot drift apart.  (Hunt round 11 on d1978e1: the hold budget was an env.sh export only the column read, the act
# budget had act -min 0.0 and gave itself 0.10 P launch where the column assumed 0.06 P.)
#   qb_act_hold    QC_ACT_HOLD_HUB (ns): the act hold budget H, allocated once, to the act source (R81, PI decision).
#                  Basis of 0.10 ns: R80 [M] act -> u_pe hold demand 0.066-0.070 ns at ff / ml plus a derate spread up to
#                  0.074 ns (R80 [M]: without it the column-0 launch bound was applied to all 8 columns, 18042 hold
#                  buffers in u_pe)
#   qb_act_earliest <E>   THE hold guarantee of the chain (R108): act changes no earlier than E + H, E = the clock edge
#                  at the block's own flops in its frame (source: its insertion delay L; column: its early register clock
#                  arrival Le), the launching flop's clock -> Q INCLUDED in H.  Every column's act input -min is this (act
#                  is a point-to-point chain of identical columns, each adding its feedthrough, so the earliest act arrival
#                  at any column is the source's guaranteed minimum).  (R108 [S]: the column assumed Le + Tq x early
#                  derate + H, but the source's output -min bounds its whole launch, clock -> Q included, by H: Tq was
#                  counted twice, a column hold margin no driver gave.)
#   qb_act_out_min <E>    the output -min of every act driver, the same guarantee stated at the driving port:
#                  U_hold - (E + H) (U_hold = QC_UNC_HOLD: the timer adds it to the port's own hold check, and the contract
#                  charges it once, at the capturing column's act flop; R79, PI decision).  The act source's act output
#                  (blocks/act/io_budget.tcl) and every column's act_o, the driver of the next column (blocks/col/
#                  io_budget.tcl qb5_act_o_min), so each delivers exactly E + H.  (R108: the source had -(L + H) and
#                  delivered H + U_hold while every act_o delivered H.)
#   qb_act_launch  QB_ACT_LAUNCH (fraction of P): the act source's launch (clock -> Q of its last act pipe flop + wire to
#                  column 0's act pins): the source's act output -max = (1 - launch) P - U (U = setup uncertainty, counted
#                  once, on the top-level flop -> flop path), the column's act input -max = launch P + its upstream
#                  feedthroughs (blocks/col/io_budget.tcl)
#   qb_act_tran_window  {QB_ACT_TRAN_LO QB_ACT_TRAN_HI} (R135): the act[b] input transition window of every column around
#                  T, its own act_o[b] transition fixed point (blocks/col/io_budget.tcl qb5_act_tran_fix): per bit and edge
#                  min = LO x T (hold), max = HI x T (setup, slew), in PrimeTime (sign-off, DMSA ECO) and ICC2 alike, and
#                  the act source's act[b] transitions must lie in it (qb_act_in_judge).  Error unless 0 < LO <= 1 <= HI
#                  (T itself, the next column's act[b] driven by this act_o[b], lies in the window).  (R135 [M] col r135 /
#                  act a135: with min = max = T the act source's real act[b] transitions were 0.15-1.11 T, so the column
#                  timed its act hold against an edge no driver produces.)
source [file join [file dirname [file normalize [info script]]] limits.tcl]
proc qb_act_hold {} { qb_limit QC_ACT_HOLD_HUB }
proc qb_act_launch {} { qb_limit QB_ACT_LAUNCH }
proc qb_act_tran_window {} {
    set w [list [qb_limit QB_ACT_TRAN_LO] [qb_limit QB_ACT_TRAN_HI]]
    lassign $w lo hi
    if {![string is double -strict $lo] || ![string is double -strict $hi] || $lo <= 0 || $lo > 1 || $hi < 1} {
        error "qb_act_tran_window: QB_ACT_TRAN_LO '$lo' / QB_ACT_TRAN_HI '$hi' not 0 < LO <= 1 <= HI"
    }
    return $w
}
proc qb_act_earliest {E} { expr {$E + [qb_act_hold]} }
proc qb_act_out_min {E} { expr {[qb_limit QC_UNC_HOLD] - [qb_act_earliest $E]} }
#   qb_act_in_max <per> <smax>   a column's act input -max at period <per>: launch P + <smax> (the column's -max shift:
#                  its clock arrival term + the upstream feedthroughs, blocks/col/io_budget.tcl qb5_act_smax); the contract
#                  below and the column's feedthrough delay report (signoff/pt/col_blk.tcl, R118: was 0.55 P written there)
proc qb_act_in_max {per smax} { expr {[qb_act_launch] * $per + $smax} }
# qb_act_chain_check <end> <lines> <per> <smax> <E>: error unless the SDC <lines> of one end's budget at period <per>
# have exactly one -max and one -min line on act[*] (end src: set_output_delay, end col: set_input_delay) and their
# values are the contract's (to the lines' 0.1 ps), given the end's own -max shift <smax> (ns: clock arrival terms, the
# column's upstream feedthroughs) and its clock edge <E> (qb_act_earliest): src -max = (1 - launch) P - U + smax, -min =
# U_hold - (E + H); col -max = launch P + smax, -min = E + H.
# Returns "act chain <end>: -max <v> -min <v> = contract (launch <f> P, hold <H> ns, U_hold <u> ns)".
proc qb_act_chain_check {end lines per smax E} {
    set U [qb_limit QC_UNC_SETUP]; set Uh [qb_limit QC_UNC_HOLD]; set H [qb_act_hold]; set a [qb_act_launch]
    switch $end {
        src { set cmd set_output_delay; set want [list [expr {(1.0 - $a) * $per - $U + $smax}] [expr {$Uh - ($E + $H)}]] }
        col { set cmd set_input_delay;  set want [list [qb_act_in_max $per $smax] [expr {$E + $H}]] }
        default { error "qb_act_chain_check: end '$end' is not src or col" }
    }
    set got {}
    foreach m {max min} w $want {
        set v [regexp -all -inline -line [format {^%s -%s (\S+) -clock qb_clk \[get_ports \{act\[\*\]\}\]$} $cmd $m] $lines]
        if {[llength $v] != 2} { error "qb_act_chain_check $end: [expr {[llength $v] / 2}] '$cmd -$m ... act\[*\]' lines (want 1)" }
        set v [lindex $v 1]
        if {![string is double -strict $v] || abs($v - $w) > 5.1e-5} {
            error "qb_act_chain_check $end: act\[*\] $cmd -$m $v != contract [format %.4f $w] (common/act_chain.tcl: launch $a P, hold $H ns, U_hold $Uh ns)"
        }
        lappend got $v
    }
    return "act chain $end: -max [lindex $got 0] -min [lindex $got 1] = contract (launch $a P, hold $H ns, U_hold $Uh ns)"
}
# The act-input record (column 0's assumptions on its act[b] inputs, which the act source must meet): written by the
# column's PrimeTime sign-off (signoff/pt/col_blk.tcl, one file out/act_in_<corner>.txt per corner, in the post step's
# content chain: common/block.sh BLK_PT_OUT), read by the act source (blocks/act/io_budget.tcl qb7_col_in: P&R load,
# sign-off load and gates).  One producer, these procs the one format:
#   QB_ACT_IN run <column run dir> commit <commit> step post label <label> corner <corner> window <lo> <hi> driver <cell>/<pin> bits <n>
#   <b> <cap> <rise_max> <fall_max> <rise_min> <fall_min>        one line per act[b]
# cap = the column's own act[b] net capacitance (pF; its act_o[b] load, blocks/col/io_budget.tcl qb5_io_caps), the four
# transitions (ns) = the act[b] input transitions the column applied: per edge the window bounds HI x T (max) and
# LO x T (min) around its own act_o[b] fixed point T (qb_act_tran_window, R135), window = the {LO HI} it was written
# with (qb_act_in_parse: error unless the limits in force; a header without it is malformed), driver = the act driver
# the column models (QB5_FT: its noise state, qb5_act_noise_driver).
# qb_act_in_commit: the commit of the flow snapshot these procs run from (common/deploy.sh VERSION "commit <c> tree
# <t>", at the snapshot root), "none" outside a snapshot
set ::QB_ACT_CHAIN_ROOT [file normalize [file join [file dirname [file normalize [info script]]] .. .. ..]]
proc qb_act_in_commit {{root ""}} {
    if {$root eq ""} { set root $::QB_ACT_CHAIN_ROOT }
    if {[catch {open [file join $root VERSION]} f]} { return none }
    gets $f l; close $f
    return [expr {[regexp {^commit ([0-9a-f]{40}) } $l -> c] ? $c : "none"}]
}
# qb_act_in_text <stamp> <driver> <bits>: the record; <stamp> = {run <dir> commit <c> step <s> label <l> corner <c>},
# <driver> = {<cell> <pin>}, <bits> = {<b> {<cap> <rise_max> <fall_max> <rise_min> <fall_min>} ...}; window = the
# limits in force (qb_act_tran_window)
proc qb_act_in_text {stamp driver bits} {
    set h "QB_ACT_IN"
    foreach k {run commit step label corner} { append h " $k [dict get $stamp $k]" }
    set out [list [format "%s window %s %s driver %s/%s bits %d" $h {*}[qb_act_tran_window] {*}$driver [expr {[llength $bits] / 2}]]]
    foreach {b v} $bits { lappend out [format "%d %.6f %.6f %.6f %.6f %.6f" $b {*}$v] }
    return [join $out "\n"]
}
# qb_act_in_parse <text>: {stamp <dict> window {<lo> <hi>} driver {<cell> <pin>} bits {<b> {5 values} ...}}; error on
# any line not of the format (a header without the window is malformed: a record from before R135), a window other
# than the limits in force (a stale record), a non-positive value, a min transition above the max of its edge, a
# repeated bit or a bit count other than the header's
proc qb_act_in_parse {text} {
    set ls [split [string trimright $text "\n"] "\n"]
    if {![regexp {^QB_ACT_IN run (\S+) commit (\S+) step (\S+) label (\S+) corner (\S+) window (\S+) (\S+) driver ([^/\s]+)/(\S+) bits (\d+)$} [lindex $ls 0] -> r c s l k wl wh dc dp n]} {
        error "qb_act_in_parse: header '[string range [lindex $ls 0] 0 160]' is not 'QB_ACT_IN run .. commit .. step .. label .. corner .. window <lo> <hi> driver <cell>/<pin> bits <n>' (malformed, or a record from before the R135 window)"
    }
    lassign [qb_act_tran_window] lo hi
    if {![string is double -strict $wl] || ![string is double -strict $wh] || $wl != $lo || $wh != $hi} {
        error "qb_act_in_parse: record window $wl $wh != the limits in force QB_ACT_TRAN_LO $lo QB_ACT_TRAN_HI $hi (stale record)"
    }
    set bits {}; set seen {}
    foreach x [lrange $ls 1 end] {
        if {![regexp {^(\d+)((?: \S+){5})$} $x -> b v] || [dict exists $seen $b]} { error "qb_act_in_parse: line '$x' is not '<new bit> <5 values>'" }
        foreach y $v { if {![string is double -strict $y] || $y <= 0} { error "qb_act_in_parse: bit $b value '$y' is not a positive number" } }
        lassign $v - rM fM rm fm
        if {$rm > $rM || $fm > $fM} { error "qb_act_in_parse: bit $b min transition above the max of its edge (rise $rm / $rM, fall $fm / $fM)" }
        dict set seen $b 1; lappend bits $b [string trim $v]
    }
    if {[llength $bits] / 2 != $n || $n == 0} { error "qb_act_in_parse: [expr {[llength $bits] / 2}] bit lines, header bits $n" }
    return [dict create stamp [dict create run $r commit $c step $s label $l corner $k] window [list $wl $wh] driver [list $dc $dp] bits $bits]
}
# qb_act_in_judge <record> <drivers> <trans>: column 0's act-input assumptions held against the act source's measured
# act[b] (blocks/act sign-off, signoff/pt/act_blk.tcl).  <drivers> = {<b> {<cell>/<pin> ...}} the leaf drivers of the
# act[b] net, <trans> = {<b> {<rise_max> <fall_max> <rise_min> <fall_min>}} its port transitions (blocks/col/io_budget.tcl
# qb5_io_tran).  Returns {<driver violators> <transition violators> <worst lines>}:
#   driver      act[b] is not driven by exactly one leaf pin of the record's driver cell / pin (the column's model:
#               identical lib cell = identical drive and CCS noise model)
#   transition  any of act[b]'s four transitions (rise / fall x max / min) outside the column's window of its edge,
#               [record <edge>_min, record <edge>_max] (R135): above it = a later arrival / worse slew than column 0
#               timed (setup), below it = an earlier one (hold); strict, at the record's 6 decimals
# Error unless the three bit sets are equal.
proc qb_act_in_judge {rec drivers trans} {
    set want [join [dict get $rec driver] /]
    set cb [lsort -integer [dict keys [dict get $rec bits]]]
    foreach {k x} [list drivers $drivers transitions $trans] {
        if {[lsort -integer [dict keys $x]] ne $cb} { error "qb_act_in_judge: act\[*\] bits of the $k ([dict size $x]) != the record's ([llength $cb])" }
    }
    set nd 0; set nt 0; set wd {}; set wt {}
    foreach {b v} [dict get $rec bits] {
        set d [dict get $drivers $b]
        if {$d ne [list $want]} { incr nd; if {![llength $wd]} { set wd "act\[$b\] drivers {$d} (want $want)" } }
        set t [dict get $trans $b]; set bad {}
        lassign $v - rM fM rm fm
        foreach e {rise_max fall_max rise_min fall_min} a $t lo [list $rm $fm $rm $fm] hi [list $rM $fM $rM $fM] {
            set a [format %.6f $a]
            if {$a < $lo || $a > $hi} { lappend bad "$e $a outside \[$lo, $hi\]" }
        }
        if {[llength $bad]} { incr nt; if {![llength $wt]} { set wt "act\[$b\] [join $bad {, }]" } }
    }
    return [list $nd $nt "driver $want: [expr {$nd ? "first $wd" : "all [llength $cb] bits"}]; transition: [expr {$nt ? "first $wt" : "all [llength $cb] bits within the column's window"}]"]
}
