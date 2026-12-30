# SAIF quality check and its measured power bounds (sourced by lib.tcl rpt_power after read_saif + report_power, with the design open;
# rpt_power lifts the message limit of Power 33-288 before read_saif).
#   saif_check <saif> <strip> <matched a/b> <total W>
# Inputs next to the SAIF: <saif>.xnets (saif_scale.py: "# mean_toggle_per_cycle <t>" + "<X fraction> <net>" per SAIF net X for more
# than half the window, NLW_* left out) and <saif>.names (every SAIF net name; saif_names.py writes it when missing or older than the SAIF).
# Names are matched EXACTLY: an index of get_nets -hierarchical (no pattern lookup: [ ] are not wildcards), and for names that are not
# nets an exact-NAME hierarchical pin lookup, checked first on a positive control (a pin name with [ ]; abort if it does not resolve).
# A hierarchical net name stands for its flat net (PARENT), which is what carries power.
#  1. Match model: design nets (flat nets with a segment outside the primitive macros) that have a segment named in the SAIF, beside
#     Vivado's "Design Nets Matched" a/b.                                                           -> status power_match_model
#  2. X: Vivado is the authority on which nets it annotated X: one [Power 33-288] per design net X more than half the time (limit
#     lifted; the warnings of this session's log are counted and checked against get_msg_config).  Every such net is classified
#     (below); every driven one (or undriven with loads) is forced to static probability 0.5, toggle rate 100 % and report_power runs
#     again (rpt/power_saif_bound.rpt).  The SAIF X names Vivado did not annotate get vectorless / propagated activity: step 3 covers
#     them.  The SAIF X names are also classified for the record: absent (no net, no pin of that name; listed in
#     rpt/power_saif_xabsent.txt), pin_no_net, no_net_entry, undriven (with / without loads), const, driven_noload, real.
#                                                                                                -> status power_xnets, power_xbound
#  3. Unmatched flat nets (no segment named in the SAIF), design and macro-internal alike (a superset of what Vivado leaves
#     unannotated): every one with a driver that is not a GND / VCC tie, and every undriven one with loads, forced to static
#     probability 0.5, toggle rate 100 % (Power 33-216 / Vivado 12-4439 rejections counted: nets whose power the cell model carries);
#     report_power -> rpt/power_saif_unmatched.pwr.rpt; delta on top of step 2.  The model may count k more matched nets than Vivado:
#     bounded by the k highest-fanout driven design nets, toggle 0 % -> 100 % (rpt/power_saif_kmatch*.rpt).
#                                                                                       -> status power_unmatched_bound, power_kmatch_bound
#  4. High-fanout (> 256 pins) R / S / CLR / PRE nets driven by logic, with annotated static probability and pin inversion (Vivado
#     honours IS_INVERTED; active-low rst_n of the rd_rst tree).  reset = driven by a register (the reset tree), sync_sr = driven by a
#     LUT (a synchronous set / clear synthesis put on R / S: functional data, e.g. the stem se; Power 33-332 can fire on it).
#                                                                                   -> status power_rst_asserted, power_sync_sr
# Reports: rpt/power_saif_xnets.rpt, rpt/power_saif_xabsent.txt, rpt/power_saif_unmatched.rpt (+ the report_power files above).
proc saif_exact {cmd nm} {
    # the object of type cmd (get_pins / get_cells) named exactly nm (they take a pattern; keep only the exact name)
    set c [concat [$cmd -quiet $nm] [$cmd -quiet [string map {[ \\[ ] \\]} $nm]]]
    foreach p $c { if {[get_property NAME $p] eq $nm} { return $p } }
    return {}
}
proc saif_leaf {o dir} { return [get_pins -quiet -leaf -of_objects $o -filter "DIRECTION == $dir"] }
# driver kind of a flat net from ALL its leaf output pins: NONE (no driver), CONST (every driver a GND / VCC cell), else the first REF_NAME
proc saif_drv {o} {
    set d [saif_leaf $o OUT]
    if {![llength $d]} { return NONE }
    set refs [lsort -unique [get_property REF_NAME [get_cells -quiet -of_objects $d]]]
    foreach r $refs { if {$r ni {GND VCC}} { return $r } }
    return CONST
}
proc saif_pw {f} {
    report_power -file $f
    set w -; set g [open $f]; regexp {Total On-Chip Power \(W\)\s*\|\s*([\d.]+)} [read $g] -> w; close $g
    return $w
}
proc saif_msgs {id} { if {[catch {get_msg_config -count -id $id} c]} { return 0 }; return $c }
# force nets to sp 0.5 / toggle 100 %; returns {forced rejected accepted} (rejections = Power 33-216 / Vivado 12-4439 messages)
proc saif_force {objs} {
    foreach id {{Power 33-216} {Vivado 12-4439}} { set_msg_config -id $id -limit 1000000 }
    set m0 [expr {[saif_msgs {Power 33-216}] + [saif_msgs {Vivado 12-4439}]}]
    if {[llength $objs]} { set_switching_activity -static_probability 0.5 -toggle_rate 100 $objs }
    set rej [expr {[saif_msgs {Power 33-216}] + [saif_msgs {Vivado 12-4439}] - $m0}]
    return [list [llength $objs] $rej [expr {[llength $objs] - $rej}]]
}
proc saif_check {saif strip matched total} {
    # inputs
    set f [open $saif.xnets]; set ls [split [string trim [read $f]] \n]; close $f
    set mean 0; set ent {}
    foreach l $ls {
        if {[regexp {^# mean_toggle_per_cycle (\S+)} $l -> mean]} { continue }
        if {[regexp {^(\S+) (\S+)$} $l -> x nm]} { lappend ent $x $nm }
    }
    set nx [expr {[llength $ent] / 2}]
    if {![file exists $saif.names] || [file mtime $saif.names] < [file mtime $saif]} {
        puts [exec python3 -B [file join $::IMPL saif_names.py] $saif --strip $strip]
    }
    # net index: NET name -> object, PAR name -> flat net name; FLAT every flat net; DES the flat nets with a segment outside the
    # primitive macros (DSP48E2, LUTRAM RAM32M ...), the model of Vivado's design nets
    set objs [get_nets -quiet -hierarchical]
    foreach c [get_property NAME [get_cells -quiet -hierarchical -filter {PRIMITIVE_LEVEL == MACRO}]] { set MAC($c) 1 }
    foreach o $objs n [get_property NAME $objs] p [get_property PARENT $objs] {
        set NET($n) $o; set PAR($n) $p; set FLAT($p) 1
        if {![info exists MAC([file dirname $n])]} { set DES($p) 1 }
    }
    # positive control of the pin lookup: a hierarchical pin whose name has [ ] must resolve to itself
    set ctl {}
    foreach c [get_cells -quiet -filter {!IS_PRIMITIVE}] {
        foreach p [get_pins -quiet -of_objects $c] { if {[string first {[} [get_property NAME $p]] >= 0} { set ctl $p; break } }
        if {[llength $ctl]} { break }
    }
    if {![llength $ctl] || [saif_exact get_pins [get_property NAME $ctl]] ne $ctl} {
        error "saif_check: pin lookup positive control failed ([expr {[llength $ctl] ? [get_property NAME $ctl] : {no pin with [ ] found}}])"
    }
    set ctlname [get_property NAME $ctl]
    # 1. match model
    set f [open $saif.names]
    while {[gets $f n] >= 0} { if {[info exists PAR($n)]} { set M($PAR($n)) 1 } }
    close $f
    set nd 0; set ndm 0
    foreach p [array names DES] { incr nd; if {[info exists M($p)]} { incr ndm } }
    st_set power_match_model "design nets (model) with a SAIF-named segment $ndm/$nd; Vivado matched $matched"
    set r [open rpt/power_saif_xnets.rpt w]
    puts $r "match model: $::ST(power_match_model)"
    puts $r "pin lookup positive control: $ctlname resolves"
    # 2a. the SAIF X names, for the record
    array set C {}
    foreach k {absent_cell_exists absent_cell_gone pin_no_net no_net_entry undriven_noload undriven_loads const driven_noload real} { set C($k) 0 }
    set a [open rpt/power_saif_xabsent.txt w]
    set lines {}
    foreach {x nm} $ent {
        if {[info exists PAR($nm)]} { set fl $PAR($nm); set how net
        } else {
            set p [saif_exact get_pins $nm]
            if {![llength $p]} {
                set k [expr {[llength [saif_exact get_cells [file dirname $nm]]] ? "absent_cell_exists" : "absent_cell_gone"}]
                incr C($k); puts $a "$k $x $nm"; continue
            }
            set n [get_nets -quiet -of_objects $p]
            if {![llength $n]} { incr C(pin_no_net); lappend lines "pin_no_net X $x $nm"; continue }
            set pn [get_property NAME [lindex $n 0]]
            if {![info exists PAR($pn)]} { incr C(no_net_entry); lappend lines "no_net_entry X $x pin $nm net $pn"; continue }
            set fl $PAR($pn); set how pin
        }
        if {![info exists NET($fl)]} { incr C(no_net_entry); lappend lines "no_net_entry X $x flat $fl $nm"; continue }
        set o $NET($fl)
        set drv [saif_drv $o]; set nld [llength [saif_leaf $o IN]]
        if {$drv eq "NONE"} { set k [expr {$nld ? "undriven_loads" : "undriven_noload"}]
        } elseif {$drv eq "CONST"} { set k const
        } elseif {!$nld} { set k driven_noload
        } else { set k real }
        incr C($k)
        lappend lines [format "%s X %s via %s driver %s leaf_loads %d flat_pins %d flat %s %s" $k $x $how $drv $nld [get_property FLAT_PIN_COUNT $o] $fl $nm]
    }
    close $a
    puts $r "SAIF nets X for > 50 % of the window (NLW excluded): $nx names; mean toggles per cycle $mean"
    foreach k [lsort [array names C]] { puts $r [format "  %-20s %6d" $k $C($k)] }
    foreach l $lines { puts $r $l }
    st_set power_xnets "SAIF X>50% names $nx: real $C(real), driven_noload $C(driven_noload), undriven_loads $C(undriven_loads),\
        undriven_noload $C(undriven_noload), const $C(const), pin_no_net $C(pin_no_net), no_net_entry $C(no_net_entry),\
        absent [expr {$C(absent_cell_exists) + $C(absent_cell_gone)}] (rpt/power_saif_xabsent.txt)"
    # 2b. the nets Vivado annotated X (Power 33-288 of this session's log)
    set lim -; catch { set lim [get_msg_config -id {Power 33-288} -limit] }
    set lg [lindex [lsort -command {apply {{a b} {expr {[file mtime $a] - [file mtime $b]}}}} [glob -nocomplain viv_a*.log]] end]
    set n288 0; array set V {}
    if {$lg ne ""} {
        set f [open $lg]
        while {[gets $f l] >= 0} { if {[regexp {\[Power 33-288\] Design net '([^']+)'} $l -> v]} { incr n288; set V($v) 1 } }
        close $f
    }
    set nmsg [saif_msgs {Power 33-288}]
    set xok [expr {$lg ne "" && $n288 == $nmsg}]   ;# the log holds every 33-288 of the session
    set xb {}; set vk {}
    foreach v [array names V] {
        set fl [expr {[info exists PAR($v)] ? $PAR($v) : $v}]
        if {![info exists NET($fl)]} { lappend vk "no_net_entry $v"; continue }
        set o $NET($fl); set drv [saif_drv $o]; set nld [llength [saif_leaf $o IN]]
        set k [expr {$drv eq "NONE" ? ($nld ? "undriven_loads" : "undriven_noload") : ($drv eq "CONST" ? "const" : ($nld ? "real" : "driven_noload"))}]
        lappend vk "$k $v"
        if {$k in {real driven_noload undriven_loads}} { lappend xb $o }
    }
    puts $r "Power 33-288 (limit $lim, log $lg): $n288 warnings, [array size V] unique nets"
    foreach l [lsort $vk] { puts $r "annotated_X $l" }
    set xb [lsort -unique $xb]
    set xw [expr {$xok ? "" : "; LOG MISMATCH: $n288 in log vs $nmsg issued, bound not valid"}]
    set w0 $total
    if {[llength $xb]} {
        set fr [saif_force $xb]
        set w1 [saif_pw rpt/power_saif_bound.rpt]
        st_set power_xbound "[format %+.3f [expr {$w1 - $w0}]] W: [llength $xb] real of [array size V] annotated-X (33-288 uncapped$xw,\
            forced/rejected/accepted $fr), absent list rpt/power_saif_xabsent.txt"
        set w0 $w1
    } else { st_set power_xbound "0 real of [array size V] annotated-X (33-288 uncapped$xw), absent list rpt/power_saif_xabsent.txt" }
    puts $r "bound X: $::ST(power_xbound)"
    # 3. unmatched flat nets: all of them (design and macro-internal), so the forced set covers whatever Vivado left unannotated
    set um {}; set nconst 0; set nund 0; set nundl 0; set nun 0; set nundes 0; set nnoent 0
    foreach p [array names FLAT] {
        if {[info exists M($p)]} { continue }
        if {![info exists NET($p)]} { incr nnoent; continue }
        incr nun
        set o $NET($p); set drv [saif_drv $o]
        if {$drv eq "CONST"} { incr nconst; continue }
        if {$drv eq "NONE"} {
            if {![llength [saif_leaf $o IN]]} { incr nund; continue }
            incr nundl
        }
        lappend um $o
        if {[info exists DES($p)]} { incr nundes }
    }
    set u [open rpt/power_saif_unmatched.rpt w]
    puts $u "unmatched flat nets $nun (+ $nnoent flat names with no net entry): forced [llength $um] ($nundes design nets, the rest inside\
        primitive macros; $nundl of them undriven with loads), GND / VCC $nconst, undriven without loads $nund"
    array set B {}
    foreach o $um { set t [lindex [split [get_property NAME $o] /] 0]; incr B($t) }
    foreach t [lsort [array names B]] { puts $u [format "  %-12s %6d" $t $B($t)] }
    foreach o [lrange $um 0 1999] { puts $u "  [saif_drv $o] [get_property NAME $o]" }
    set fr [saif_force $um]
    set w2 [expr {[llength $um] ? [saif_pw rpt/power_saif_unmatched.pwr.rpt] : $w0}]
    lassign $fr nf nrej nacc
    st_set power_unmatched_bound "[format %+.3f [expr {$w2 - $w0}]] W: accepted $nacc of $nf forced unmatched flat nets (rejected $nrej;\
        $nundes design nets), const $nconst of $nun unmatched"
    puts $u "bound unmatched: $::ST(power_unmatched_bound)"
    # 3b. k = nets the model matches beyond Vivado's count: the k highest-fanout driven design nets, toggle 0 % -> 100 %
    set va [lindex [split $matched /] 0]
    set k [expr {[string is integer -strict $va] ? $ndm - $va : 0}]
    if {$k > 0 && [string is integer -strict $va]} {
        set cand {}
        foreach p [array names DES] { if {[info exists M($p)] && [info exists NET($p)]} { lappend cand $NET($p) } }
        # collection -> names and pin counts in bulk (a collection of more than 500 objects must not be converted to a Tcl list)
        set fc [filter -quiet $cand {FLAT_PIN_COUNT > 64 && TYPE == SIGNAL}]
        set cand [lsort -integer -decreasing -index 1 [lmap n [get_property NAME $fc] c [get_property FLAT_PIN_COUNT $fc] { list $NET($n) $c }]]
        set top {}
        foreach e $cand { set o [lindex $e 0]; if {[saif_drv $o] ni {NONE CONST}} { lappend top $o }; if {[llength $top] >= $k} { break } }
        if {[llength $top] < $k} {
            st_set power_kmatch_bound "NOT BOUNDED: $k nets, only [llength $top] driven signal design nets with fanout > 64"
        } else {
            set_switching_activity -static_probability 0 -toggle_rate 0 $top
            set wa [saif_pw rpt/power_saif_kmatch0.rpt]
            saif_force $top
            set wb [saif_pw rpt/power_saif_kmatch100.rpt]
            st_set power_kmatch_bound "[format %+.3f [expr {$wb - $wa}]] W: the $k highest-fanout driven signal (non-clock) design nets (fanout\
                [get_property FLAT_PIN_COUNT [lindex $top end]]..[get_property FLAT_PIN_COUNT [lindex $top 0]]) at toggle 100 % vs 0 %"
        }
    } else { st_set power_kmatch_bound "none (model matches $ndm <= Vivado $va)" }
    puts $u "bound k-matched: $::ST(power_kmatch_bound)"
    close $u
    # 4. high-fanout R / S / CLR / PRE nets
    set rp [get_pins -quiet -hierarchical -filter {IS_LEAF && DIRECTION == IN && (REF_PIN_NAME == R || REF_PIN_NAME == S || REF_PIN_NAME == CLR || REF_PIN_NAME == PRE)}]
    set rn {}
    foreach p [lsort -unique [get_property PARENT [get_nets -quiet -of_objects $rp]]] { if {[info exists NET($p)]} { lappend rn $NET($p) } }
    set nrst 0; set nasrt 0; set ssr {}
    foreach n [filter -quiet $rn {FLAT_PIN_COUNT > 256}] {
        set ref [saif_drv $n]
        if {$ref in {NONE CONST}} { continue }
        set kd [expr {[string match FD* $ref] ? "reset" : "sync_sr"}]
        set sp -; catch { regexp {static probability = ([\d.eE+-]+)} [report_switching_activity -return_string $n] -> sp }
        set rpins [filter -quiet [saif_leaf $n IN] {REF_PIN_NAME == R || REF_PIN_NAME == S || REF_PIN_NAME == CLR || REF_PIN_NAME == PRE}]
        set ninv [llength [filter -quiet $rpins {IS_INVERTED}]]
        set inv [expr {$ninv * 2 > [llength $rpins]}]
        set as [expr {[string is double -strict $sp] ? ($inv ? 1.0 - $sp : $sp) : "-"}]
        if {$kd eq "reset"} {
            incr nrst
            if {[string is double -strict $as] && $as > 0.5} { incr nasrt }
        } else { lappend ssr "$n asserted $as" }
        puts $r "rstnet $kd pins [get_property FLAT_PIN_COUNT $n] driver $ref static_probability $sp inverted_pins $ninv/[llength $rpins] asserted_fraction $as $n"
    }
    close $r
    st_set power_rst_asserted "$nasrt of $nrst high-fanout reset nets (register-driven) asserted > 50 %"
    st_set power_sync_sr "[llength $ssr] LUT-driven sync set / clear nets on R / S (> 256 pins)[expr {[llength $ssr] ? ": [join $ssr {; }]" : ""}]"
}
