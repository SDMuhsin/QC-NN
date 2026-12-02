# IO budget of the act-supply hard block qb_act2_blk (results/r7c.md), fractions of the period P, relative to the
# clock at the top-level flops; after CTS shifted by the block insertion delay L (inputs + L, outputs - L), as
# blocks/col/io_budget.tcl for the column block.  Used by the act DC (synth/act_dc_hook.tcl, qb7_io_apply) and by the act
# P&R / sign-off (blocks/act: qb5_io_apply on the same fractions, below).  Knobs QB7_DIN / QB7_CIN (environment; declared below, so DC records them in
# run.env: flow/tsmc65/common/knobs.tcl).
#   data in   s_q (S read, 2 048 b) / m_q (map read, 512 b): S / map macro clk->Q + top rotator / mux + wire; the block
#             only registers them (sdq / rdq): max QB7_DIN (default 0.70 P), min 0.05 P
#   ctl in    pass commands, tokens, load permissions, flag port (sequencer / glue): max QB7_CIN (default 0.40 P)
#   rst_n     max QB_RST_IN (0.50 P; R132, PI decision: a clocked data input of every block budget, blocks/col/io_budget.tcl
#             qb5_rst_check), min 0.05 P as the other inputs here (P&R / sign-off: Le + Tq, below)
#   act out   4 608 b, from the last act pipe flop straight to column 0's act pins (abutted): the source end of the act
#             chain (common/act_chain.tcl, R107; one contract with the column's act input): the block may use
#             QB_ACT_LAUNCH (0.12 P, R132) for clk->Q + pin wire, which is what the column's act input budget assumes; U (setup
#             uncertainty) is counted on the column side, so the output delay is (1 - QB_ACT_LAUNCH) P - U.  min:
#             the chain's hold guarantee at a driving port, qb_act_out_min L = U_hold - (L + QC_ACT_HOLD_HUB): act changes
#             no earlier than H after the clock edge, this block's clock -> Q included (R81 budget; R108 one guarantee
#             with the column's act input and act_o, common/act_chain.tcl).  (Hunt round 11 on d1978e1: the launch
#             was a knob QB7_AOUT of default 0.10 P and the min 0.0, two values beside the column's.)
#   ctl out   busy / done / l_pos / map and S read port / descriptors / err: block may use 0.40 P (output 0.60 P)
# setup uncertainty U: common/limits.txt through qb_limit (R102; before, QC_UNC_SETUP was read from the environment with
# its own default 0.25, outside the committed limits)
source [file join [file dirname [file normalize [info script]]] .. .. common act_chain.tcl]
qc_knobs_declare {QB7_DIN 0.70 QB7_CIN 0.40}
proc qb7_budget {} {
    return [list \
        in  {s_q[*] m_q[*]}                                    [qc_knob QB7_DIN] 0.05 0 \
        in  {start[*] c_* tgo[*] l_ok[*] l_seq* f_*}           [qc_knob QB7_CIN] 0.05 0 \
        in  {rst_n}                                            [qb_limit QB_RST_IN] 0.05 0 \
        out {act[*]}                                           [expr {1.0 - [qb_act_launch]}] 0.0 1 \
        out {busy[*] done[*] l_pos* m_ren m_ra[*] m_ctx s_ren s_ra[*] s_ctx d_* a_* err} 0.60 0.0 0]
}
# SDC lines at period per, shifted by the insertion delay L (0 for ideal clocks); act -min = qb_act_out_min L; the act
# lines checked against the act chain contract (common/act_chain.tcl qb_act_chain_check), the rst_n lines as every
# block's (blocks/col/io_budget.tcl qb5_rst_check: sourced below, called at DC time)
proc qb7_io_lines {per {L 0.0}} {
    set out {}
    set U [qb_limit QC_UNC_SETUP]
    foreach {d pats mx mn subu} [qb7_budget] {
        set s [expr {$d eq "in" ? $L : -$L}]
        set su [expr {$subu ? $U : 0.0}]
        set cmd [expr {$d eq "in" ? "set_input_delay" : "set_output_delay"}]
        lappend out [format "%s -max %.4f -clock qb_clk \[get_ports {%s}\]" $cmd [expr {$mx * $per + $s - $su}] $pats]
        lappend out [format "%s -min %.4f -clock qb_clk \[get_ports {%s}\]" $cmd [expr {$pats eq {act[*]} ? [qb_act_out_min $L] : $mn * $per + $s}] $pats]
    }
    qb_act_chain_check src [join $out "\n"] $per [expr {-$L}] $L
    qb5_rst_check [join $out "\n"] [expr {[qb_limit QB_RST_IN] * $per + $L}] [expr {0.05 * $per + $L}]
    return [join $out "\n"]
}
proc qb7_io_apply {per {L 0.0}} { foreach l [split [qb7_io_lines $per $L] "\n"] { uplevel #0 $l } }
# P&R and sign-off (ICC2 / PrimeTime of blocks/act, the shared block driver): the column's budget procs (blocks/col/
# io_budget.tcl qb5_io_apply, as the regression block) on this block's class table, the -max fractions of qb7_budget.
# Their frame: inputs -max + Ll, outputs -max - Le; act out = the act chain driver (qb5_act_drv: -max - U, -min
# qb_act_out_min Le, contract-checked as the source end, qb_act_chain_check src); every other output -min -Ll, every other
# input -min Le + Tq x early derate (qb5_hold_min, the column's period-independent bound, R77; the DC lines above keep
# their 0.05 P).
set ::QB5_BUDGET [concat {*}[lmap {d pats mx mn subu} [qb7_budget] { list $d $pats $mx }]]
source [file join [file dirname [file normalize [info script]]] .. col io_budget.tcl]
# Column 0's act-input record (common/act_chain.tcl qb_act_in_*): act[b] drives column 0's act[b], so its load in P&R
# (icc2.cfg P(IO_LOAD)) and sign-off (signoff/pt/act_blk.tcl) is column 0's own act[b] net, and the sign-off holds act[b]
# to the act drive model column 0 assumed (driver, its input slews, act wire: R138).  One producer: the column run ACT_COLRUN (blocks/act/act.env; run.sh
# exports it), its post step's out/act_in_<corner>.txt.  qb7_col_in <corner> returns the record (qb_act_in_parse) once it
# is fresh, error otherwise:
#   chain   the column's post record of the corner holds for its label of out/ (common/block.sh blk_chain_check pt: the
#           file is what that session wrote, unchanged since, with every other file of the session)
#   stamp   run = ACT_COLRUN, step post, corner, label = the column's label of out/, commit = a commit and the one of the
#           flow the column's post step ran (its summary.txt BLK_KNOBS <blk> post line names the flow; common/deploy.sh
#           VERSION of that snapshot)
# and logs one QB7_COL_IN line (file md5 + stamp).
set ::QB7_FLOW [file normalize [file join [file dirname [file normalize [info script]]] .. ..]]
proc qb7_col_in {c} {
    if {![info exists ::env(ACT_COLRUN)]} { error "qb7_col_in: ACT_COLRUN (the column run, blocks/act/act.env) not set" }
    set r [file normalize $::env(ACT_COLRUN)]; set f $r/out/act_in_$c.txt
    foreach {v p} [list t $f l $r/out/label.txt s $r/summary.txt] {
        if {[catch {open $p} h]} { error "qb7_col_in: no $p (the column run's post step writes it)" }
        set $v [read $h]; close $h
    }
    set l [string trim $l]
    if {[catch {exec bash -c {. "$0/common/block.sh" && d=$1 && blk_chain_check pt "$2" "$3"} $::QB7_FLOW $r $c $l} e]} {
        error "qb7_col_in $c: the column's post record does not hold: $e"
    }
    set rec [qb_act_in_parse $t]
    set ks [lmap x [regexp -all -inline -line {^BLK_KNOBS \S+ post \S+ flow (\S+)} $s] { set x }]
    set vc [expr {[llength $ks] ? [qb_act_in_commit [file join [lindex $ks end] .. ..]] : "none"}]
    set want [dict create run $r commit $vc step post label $l corner $c]
    dict for {k w} $want {
        set g [dict get $rec stamp $k]
        if {$g ne $w || ($k eq "commit" && ![regexp {^[0-9a-f]{40}$} $g])} {
            error "qb7_col_in $c: $f stamp $k '$g', want '$w' (the column run's [expr {$k eq "commit" ? "flow snapshot commit of its post step" : $k}])"
        }
    }
    puts "QB7_COL_IN $c $f md5 [lindex [exec md5sum $f] 0] run $r commit $vc label $l bits [expr {[llength [dict get $rec bits]] / 2}] driver [join [dict get $rec driver] /]"
    return $rec
}
# qb7_caps <record>: {<b> <cap> ...} (qb5_io_load act); qb7_col_caps_icc2: those of the current scenario func_<c>
# (flow/icc2/init.tcl), ICC2's P(IO_LOAD) measure (called with a capacitance prefix it does not need)
proc qb7_caps {rec} { concat {*}[lmap {b v} [dict get $rec bits] { list $b [lindex $v 0] }] }
proc qb7_col_caps_icc2 {capof} {
    if {![regexp {^func_(.+)$} [get_object_name [current_scenario]] -> c]} { error "qb7_col_caps_icc2: scenario [get_object_name [current_scenario]] is not func_<corner>" }
    qb7_caps [qb7_col_in $c]
}
