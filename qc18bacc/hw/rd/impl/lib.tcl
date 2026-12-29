# Procedures of the implementation flow (flow.tcl): run inputs, status file, metrics, standard reports, power.
# status.txt = one "key value" line per field; it survives a relaunch (st_load), so metrics of finished steps stay.

# ---- run inputs: paths in run.cfg are relative to src/ (the shipped tree) unless they start with gen/ (generated inputs in the run dir)
proc cfg_path {p} { if {[string match gen/* $p]} { return $p } else { return src/$p } }
proc cfg_files {} {
    global CFG
    set out {}
    foreach p $CFG(files) {
        set m [lsort [glob -nocomplain [cfg_path $p]]]
        if {[llength $m] == 0} { error "file pattern $p matches nothing" }
        lappend out {*}$m
    }
    return $out
}

# ---- status
set ST_KEYS {run host version strategy top period step state verdict updated wns whs unrouted route_errors w35_447 hardblock_warn clb_pct lut ff b36 dsp power_w power_src power_matched power_xnets}
proc st_load {} {
    global ST CFG
    array set ST {}
    if {[file exists status.txt]} {
        set f [open status.txt]
        foreach l [split [read $f] "\n"] { if {[regexp {^(\S+) (.*)$} $l -> k v]} { set ST($k) $v } }
        close $f
    }
    set ST(run) [file tail [pwd]]
    set ST(host) [info hostname]
    set ST(strategy) $CFG(strategy)
    set ST(top) $CFG(top)
    if {[file exists VERSION]} { set f [open VERSION]; gets $f ST(version); close $f }
}
proc st_set {args} { global ST; foreach {k v} $args { set ST($k) $v } }
proc st_write {} {
    global ST ST_KEYS
    set ST(updated) [clock format [clock seconds] -format {%Y-%m-%d %H:%M:%S}]
    set ST(w35_447) [count_35_447]
    set f [open status.txt w]
    foreach k $ST_KEYS { if {[info exists ST($k)]} { puts $f "$k $ST($k)" } }
    foreach k [lsort [array names ST]] { if {[lsearch $ST_KEYS $k] < 0} { puts $f "$k $ST($k)" } }
    close $f
}
# router completion-mode warnings (Route 35-447) over every Vivado log of the run
proc count_35_447 {} {
    set n 0
    foreach lg [glob -nocomplain viv_*.log] {
        set f [open $lg]
        while {[gets $f l] >= 0} { if {[regexp {^(CRITICAL )?WARNING: \[Route 35-447\]} $l]} { incr n } }
        close $f
    }
    return $n
}

# ---- metrics
proc timing_wns {} { return [get_property SLACK [get_timing_paths -max_paths 1 -setup]] }
proc timing_whs {} { return [get_property SLACK [get_timing_paths -max_paths 1 -hold]] }
# used / util % of a report_utilization row whose first column is `name`
proc util_row {txt name} {
    foreach l [split $txt "\n"] {
        set c [split $l |]
        if {[llength $c] >= 7 && [string trim [lindex $c 1]] eq $name} { return [list [string trim [lindex $c 2]] [string trim [lindex $c end-1]]] }
    }
    return {- -}
}
proc st_util {} {
    set u [report_utilization -return_string]
    lassign [util_row $u CLB] clb clbp
    st_set clb_pct $clbp lut [lindex [util_row $u {CLB LUTs}] 0] ff [lindex [util_row $u {CLB Registers}] 0] \
        b36 [lindex [util_row $u {RAMB36/FIFO*}] 0] dsp [lindex [util_row $u DSPs] 0]
}
proc route_counts {} {
    set r [report_route_status -return_string]
    set routable 0; set full 0; set err 0
    regexp {# of routable nets\.*\s*:\s*(\d+)} $r -> routable
    regexp {# of fully routed nets\.*\s*:\s*(\d+)} $r -> full
    regexp {# of nets with routing errors\.*\s*:\s*(\d+)} $r -> err
    return [list [expr {$routable - $full}] $err]
}
proc st_metrics {step} {
    global ST
    if {![catch {get_property PERIOD [lindex [get_clocks] 0]} p] && $p ne ""} { st_set period $p }   ;# constrained period (launch.sh -p / xdc default)
    if {$step in {synth opt}} { return }
    st_set wns [timing_wns] whs [timing_whs]
    if {$step in {place postroute}} { st_util }
    if {$step in {route postroute}} {
        lassign [route_counts] unr err
        st_set unrouted $unr route_errors $err
        set ok [expr {$ST(wns) >= 0 && $ST(whs) >= 0 && $unr == 0 && $err == 0 && [count_35_447] == 0}]
        st_set verdict [expr {$ok ? "PASS" : "FAIL"}]
    }
}

# ---- reports of the routed design (rpt/)
proc rpt_full {} {
    global CFG
    report_utilization -file rpt/route_util.rpt
    report_utilization -hierarchical -hierarchical_depth 12 -file rpt/route_util_hier.rpt
    report_timing_summary -max_paths 20 -file rpt/timing_summary.rpt
    report_route_status -file rpt/route_status.rpt
    report_timing -max_paths 200 -nworst 1 -unique_pins -sort_by slack -file rpt/paths200.rpt
    report_timing -hold -max_paths 50 -nworst 1 -unique_pins -sort_by slack -file rpt/hold50.rpt
    if {$CFG(focus) ne ""} {
        # in-design register-to-register worst 200 (both ends inside the focus cells): the harness or chip shell cannot hide them
        set fc [get_cells -hier -filter "IS_SEQUENTIAL && NAME =~ $CFG(focus)"]
        report_timing -from $fc -to $fc -max_paths 200 -nworst 1 -unique_pins -sort_by slack -file rpt/focus200.rpt
    }
    report_drc -file rpt/drc.rpt
    report_design_analysis -congestion -file rpt/congestion.rpt
    report_high_fanout_nets -max_nets 30 -file rpt/hfn.rpt
    rpt_hardblock rpt/hardblock.rpt
}
# hard-block pipeline registers (advisory: not part of the verdict): every used RAMB / URAM read port (its data outputs drive a net) and DSP stage,
# with the cells that lack the register; status hardblock_warn = used read ports without the output register + DSPs not fully registered
proc rpt_hardblock {file} {
    set f [open $file w]
    set warn 0
    set chk {RAMB36E2 {DOA_REG DOUTADOUT* DOB_REG DOUTBDOUT*} RAMB18E2 {DOA_REG DOUTADOUT* DOB_REG DOUTBDOUT*} URAM288 {OREG_A DOUT_A* OREG_B DOUT_B*}
             DSP48E2 {AREG {} BREG {} MREG {} PREG {}}}
    foreach {ref props} $chk {
        set cells [get_cells -quiet -hier -filter "REF_NAME == $ref"]
        set miss {}
        foreach c $cells {
            set m {}
            foreach {p pins} $props {
                if {$pins ne "" && [llength [get_pins -quiet -of_objects $c -filter "REF_PIN_NAME =~ $pins && IS_CONNECTED"]] == 0} continue
                if {[get_property $p $c] == 0} { lappend m $p }
            }
            if {[llength $m]} { lappend miss "$c [join $m ,]"; incr warn [expr {$ref eq "DSP48E2" ? 1 : [llength $m]}] }
        }
        puts $f "HB $ref cells [llength $cells] cells_with_unregistered_used_port_or_stage [llength $miss]"
        foreach x [lrange $miss 0 199] { puts $f "  $x" }
    }
    puts $f "HB hardblock_warn $warn (advisory)"
    close $f
    st_set hardblock_warn $warn
}
# power: vector-based when run.cfg gives a SAIF (CFG(saif), scope CFG(saif_strip)), otherwise vectorless (labelled so in the status)
proc rpt_power {} {
    global CFG
    if {$CFG(saif) ne ""} {
        read_saif -strip_path $CFG(saif_strip) [cfg_path $CFG(saif)]
        set src saif; set file rpt/power_saif.rpt
    } else {
        set src vectorless; set file rpt/power_vectorless.rpt
    }
    report_power -file $file
    set w -; set m -
    set f [open $file]; set r [read $f]; close $f
    regexp {Total On-Chip Power \(W\)\s*\|\s*([\d.]+)} $r -> w
    regexp {Design Nets Matched\s*\|[^(|]*\((\d+/\d+)\)} $r -> m
    st_set power_w $w power_src $src power_matched $m
    if {$src eq "saif" && [file exists [cfg_path $CFG(saif)].xnets]} { st_set power_xnets [saif_xnets [cfg_path $CFG(saif)].xnets $m] }
}
# saif_xnets <list> <matched a/b>: the nets that stay X over the whole SAIF window (list of saif_scale.py, NLW_* unconnected pins left out),
# looked up in the open design: "real" = a net with a leaf driver and a leaf load (its activity is lost: must be ~0); the others are
# names of the functional netlist only (bus bits with no net, dangling hierarchical segments), with no power.  -> rpt/power_saif_xnets.rpt,
# returns "<real> real of <n> X (<real / design nets> %)"
proc saif_xnets {list matched} {
    set f [open $list]; set names [split [string trim [read $f]] \n]; close $f
    set real {}; set gone 0; set dang 0
    foreach nm $names {
        if {$nm eq ""} { continue }
        set n [lindex [get_nets -quiet $nm] 0]
        if {$n eq ""} { incr gone; continue }
        if {[llength [get_pins -quiet -leaf -of_objects $n -filter {DIRECTION == OUT}]] &&
            [llength [get_pins -quiet -leaf -of_objects $n -filter {DIRECTION == IN}]]} { lappend real $nm } else { incr dang }
    }
    set tot [lindex [split $matched /] 1]
    set pct [expr {[string is integer -strict $tot] && $tot > 0 ? [format %.4f [expr {100.0 * [llength $real] / $tot}]] : "-"}]
    set f [open rpt/power_saif_xnets.rpt w]
    puts $f "X over the whole window: [llength $names] names; no net in the design $gone; no leaf driver or load $dang; real (driven and loaded) [llength $real] = $pct % of $tot design nets"
    foreach nm $real { puts $f "real $nm" }
    close $f
    return "[llength $real] real of [llength $names] X ($pct %)"
}
