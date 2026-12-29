# SAIF quality check and its power bound (sourced by lib.tcl rpt_power after read_saif + report_power, with the design open).
#   saif_check <xnets> <matched a/b> <total W>
# <xnets> (saif_scale.py): "# mean_toggle_per_cycle <t>" + one "<X fraction> <net>" line per SAIF net that is X for more than half the
# window (NLW_* unconnected pins left out).  Every name is matched EXACTLY against the hierarchical net names of the design (an index of
# get_nets -hierarchical; no pattern lookup, so [ ] in names are not wildcards) and classified:
#   dead      no net of that name, or a net with no leaf driver or no leaf load (bus bits of the functional netlist only): no power;
#   real      driven and loaded: its activity is missing from the SAIF.  Kind: reset (a load is an R / S / CLR / PRE / RST* pin),
#             program (program loader / broadcast / program-latch nets), data (the rest).
# Bound: every real net gets the design's mean activity (static probability 0.5, toggle rate = mean toggles per cycle), resets their
# deasserted level (static probability 0, or 1 on inverted (active-low) pins; no toggles); report_power again -> rpt/power_saif_bound.rpt.  Also lists the high-fanout reset
# nets (> 256 pins, logic-driven) with their annotated activity and pin polarity (Power 33-332).  -> rpt/power_saif_xnets.rpt; status
# power_xnets, power_xbound, power_rst_asserted.
proc saif_check {list matched total} {
    set f [open $list]; set ls [split [string trim [read $f]] \n]; close $f
    set mean 0; set ent {}
    foreach l $ls {
        if {[regexp {^# mean_toggle_per_cycle (\S+)} $l -> mean]} { continue }
        if {[regexp {^(\S+) (\S+)$} $l -> x nm]} { lappend ent $x $nm }
    }
    set nx [expr {[llength $ent] / 2}]
    set objs [get_nets -quiet -hierarchical]
    foreach o $objs n [get_property NAME $objs] { set NET($n) $o }
    set hit 0
    array set C {}
    set real {}
    foreach {x nm} $ent {
        set w [expr {$x >= 0.999 ? "whole" : "part"}]
        if {![info exists NET($nm)]} { incr C(dead,$w); continue }
        incr hit
        set o $NET($nm)
        set drv [get_pins -quiet -leaf -of_objects $o -filter {DIRECTION == OUT}]
        set ld [get_pins -quiet -leaf -of_objects $o -filter {DIRECTION == IN}]
        if {![llength $drv] || ![llength $ld]} { incr C(dead,$w); continue }
        if {[lsearch -regexp [get_property REF_PIN_NAME $ld] {^(R|S|CLR|PRE|RST.*)$}] >= 0} { set k reset
        } elseif {[regexp {(^|/)(u_pgd|u_bc_bus|u_bc_ln|u_bc_lp|u_bc|u_pg)(/|$)|(^|/)(ln_d|bus_d|bus_q|pl_d)} $nm]} { set k program
        } else { set k data }
        incr C($k,$w)
        lappend real [list $nm $x $k [llength $ld] [get_property REF_NAME [get_cells -of_objects [lindex $drv 0]]] $o]
    }
    set tot [lindex [split $matched /] 1]
    set nr [llength $real]
    set pct [expr {[string is integer -strict $tot] && $tot > 0 ? [format %.4f [expr {100.0 * $nr / $tot}]] : "-"}]
    set r [open rpt/power_saif_xnets.rpt w]
    puts $r "SAIF nets X for > 50 % of the window (NLW excluded): $nx names, [llength [array names NET]] hierarchical net names in the design, $hit names found"
    foreach k {dead reset program data} { puts $r [format "%-8s whole-window %6d  partly (>50 %%) %6d" $k [expr {[info exists C($k,whole)] ? $C($k,whole) : 0}] [expr {[info exists C($k,part)] ? $C($k,part) : 0}]] }
    puts $r "real (driven and loaded) $nr = $pct % of $tot design nets; mean toggles per cycle $mean"
    foreach e $real { lassign $e nm x k fo ref; puts $r "real $k X [format %.3f $x] fanout $fo driver $ref $nm" }
    # high-fanout reset nets and their annotated activity (Power 33-332)
    set rp [get_pins -quiet -hierarchical -filter {IS_LEAF && DIRECTION == IN && (REF_PIN_NAME == R || REF_PIN_NAME == S || REF_PIN_NAME == CLR || REF_PIN_NAME == PRE)}]
    set rn {}
    foreach p [lsort -unique [get_property PARENT [get_nets -quiet -of_objects $rp]]] { if {[info exists NET($p)]} { lappend rn $NET($p) } }
    # driven by logic (not a GND / VCC tie); asserted fraction = static probability, or 1 - it when the reset pins are inverted
    # (active-low rst_n on R / S with IS_INVERTED, the rd_rst tree): Power 33-332 does not look at the pin inversion
    set hf {}; set nasrt 0
    foreach n [filter -quiet $rn {FLAT_PIN_COUNT > 256}] {
        set dc [get_cells -quiet -of_objects [get_pins -quiet -leaf -of_objects $n -filter {DIRECTION == OUT}]]
        if {[llength $dc] && [get_property REF_NAME [lindex $dc 0]] ni {GND VCC}} { lappend hf $n }
    }
    puts $r "high-fanout reset nets (> 256 pins) driven by logic: [llength $hf]"
    foreach n $hf {
        set sp -; catch { regexp {static probability = ([\d.eE+-]+)} [report_switching_activity -return_string $n] -> sp }
        set rpins [filter -quiet [get_pins -quiet -leaf -of_objects $n -filter {DIRECTION == IN}] {REF_PIN_NAME == R || REF_PIN_NAME == S || REF_PIN_NAME == CLR || REF_PIN_NAME == PRE}]
        set ninv [llength [filter -quiet $rpins {IS_INVERTED}]]
        set inv [expr {$ninv * 2 > [llength $rpins]}]
        set as [expr {[string is double -strict $sp] ? ($inv ? 1.0 - $sp : $sp) : "-"}]
        if {[string is double -strict $as] && $as > 0.5} { incr nasrt }
        puts $r "rstnet pins [get_property FLAT_PIN_COUNT $n] static_probability $sp inverted_pins $ninv/[llength $rpins] asserted_fraction $as $n"
    }
    st_set power_rst_asserted "$nasrt of [llength $hf] high-fanout reset nets asserted > 50 %"
    if {$nr == 0} {
        close $r
        st_set power_xnets "0 real of $nx X>50% names" power_xbound "none (no real X net)"
        return
    }
    foreach e $real {
        lassign $e nm x k fo ref o
        if {$k eq "reset"} {
            set rpins [filter -quiet [get_pins -quiet -leaf -of_objects $o -filter {DIRECTION == IN}] {REF_PIN_NAME == R || REF_PIN_NAME == S || REF_PIN_NAME == CLR || REF_PIN_NAME == PRE}]
            set off [expr {[llength [filter -quiet $rpins {IS_INVERTED}]] * 2 > [llength $rpins] ? 1 : 0}]   ;# deasserted level (active-low pins: 1)
            set_switching_activity -static_probability $off -toggle_rate 0 $o
        } else { set_switching_activity -static_probability 0.5 -toggle_rate [expr {100.0 * $mean}] $o }
    }
    report_power -file rpt/power_saif_bound.rpt
    set b -; set g [open rpt/power_saif_bound.rpt]; regexp {Total On-Chip Power \(W\)\s*\|\s*([\d.]+)} [read $g] -> b; close $g
    puts $r "bound: real X nets at mean activity, resets deasserted: total $b W (SAIF $total W)"
    close $r
    set d [expr {[string is double -strict $b] && [string is double -strict $total] ? [format %+.3f [expr {$b - $total}]] : "-"}]
    st_set power_xnets "$nr real ($pct %) of $nx X>50% names" power_xbound "$b W ($d W)"
}
