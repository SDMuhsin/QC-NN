# Resumable Vivado implementation flow (batch):  vivado -mode batch -source src/qc18bacc/hw/rd/impl/flow.tcl -tclargs <run dir>
# The run dir holds run.cfg (CFG array: top part files xdc mode strategy jobs focus saif saif_strip period), VERSION, src/ (the shipped tree) and gen/
# (generated inputs).  Steps synth opt place physopt route postroute each end with <step>.dcp and then the marker
# done/<step> (written after write_checkpoint returns, holding the dcp size); reports and power add only markers.  A relaunch skips every step with a valid marker and opens the newest checkpoint,
# so a crash, reboot or kill costs at most the step that was running.  status.txt is rewritten after every step (impl/lib.tcl).
# run.cfg CFG(from_dcp) non-empty: reports-only run (reports + power) from that routed checkpoint (launch.sh -D); with CFG(reroute) 1 a reroute run
# (impl/reroute.sh): step postroute = reroute (incremental route_design, post-route phys_opt when WNS < 0) -> postroute.dcp, reports, power.
# Environment RD_STOP_AFTER=<step>: end the session after that step (inspection; a relaunch continues from its checkpoint).
set RUN [file normalize [lindex $argv 0]]
cd $RUN
set IMPL [file dirname [file normalize [info script]]]
source run.cfg
if {![info exists CFG(from_dcp)]} { set CFG(from_dcp) "" }
if {![info exists CFG(reroute)]} { set CFG(reroute) 0 }
# CFG(period) non-empty (launch.sh -p): clock period in ns for xdc files that read ::RD_PERIOD (e.g. impl/chip_ooc.xdc; their default otherwise)
if {[info exists CFG(period)] && $CFG(period) ne ""} { set ::RD_PERIOD $CFG(period) }
source $IMPL/lib.tcl
source $IMPL/strat/$CFG(strategy).tcl
set_param general.maxThreads $CFG(jobs)
file mkdir done rpt
st_load

set DCP_STEPS {synth opt place physopt route postroute}
set ALL_STEPS [concat $DCP_STEPS {reports power}]
# run from a routed checkpoint (CFG(from_dcp) on this host): reports + power from that dcp; with CFG(reroute) 1 first step postroute = reroute
if {$CFG(from_dcp) ne ""} { set DCP_STEPS [expr {$CFG(reroute) ? {postroute} : {}}]; set ALL_STEPS [concat $DCP_STEPS {reports power}] }
proc step_synth {} {
    global CFG S
    foreach f [cfg_files] {
        switch -glob -- $f { *.vhd - *.vhdl { read_vhdl $f } *.v { read_verilog $f } default { read_verilog -sv $f } }
    }
    foreach x $CFG(xdc) { read_xdc -unmanaged [cfg_path $x] }
    set mode [expr {$CFG(mode) eq "ooc" ? {-mode out_of_context} : {}}]
    synth_design -top $CFG(top) -part $CFG(part) {*}$mode {*}$S(synth)
    report_utilization -file rpt/synth_util.rpt
}
proc step_opt {}       { global S; opt_design {*}$S(opt) }
proc step_place {}     { global S; place_design {*}$S(place); report_utilization -file rpt/place_util.rpt }
proc step_physopt {}   { global S; phys_opt_design {*}$S(physopt) }
proc step_route {}     { global S; route_design {*}$S(route) }
proc step_postroute {} {
    global S CFG
    if {$CFG(reroute)} { reroute } elseif {[timing_wns] < 0 || $S(postroute) ne ""} { phys_opt_design {*}$S(postroute) }
}
# reroute run (step postroute when CFG(reroute) is 1), the strategy's options throughout: incremental route_design (keeps every legal route,
# re-routes the nets with resource conflicts / unrouted pins), again while the route is illegal; post-route phys_opt_design when WNS < 0, then
# route_design again (phys_opt may have changed routing) and while still illegal.  At most RR_MAX_PASSES route_design passes in all.
set RR_MAX_PASSES 3
proc route_legal {} { lassign [route_counts] u e; return [expr {$u == 0 && $e == 0}] }
proc reroute {} {
    global S RR_MAX_PASSES
    route_design {*}$S(route)
    set n 1
    while {$n < $RR_MAX_PASSES && ![route_legal]} { route_design {*}$S(route); incr n }
    if {[timing_wns] < 0} {
        phys_opt_design {*}$S(postroute)
        set again 1
        while {$n < $RR_MAX_PASSES && ($again || ![route_legal])} { route_design {*}$S(route); incr n; set again 0 }
    }
    st_set reroute_passes $n
}
proc step_reports {}   { rpt_full }
proc step_power {}     { rpt_power }

# resume point: first step without a valid marker; open the newest checkpoint before it.  A marker holds the size of its checkpoint and is
# written only after write_checkpoint returned, so a dcp truncated by a crash (or a missing one) never counts: its step runs again.
proc marker_ok {s} {
    global DCP_STEPS
    if {![file exists done/$s]} { return 0 }
    if {[lsearch $DCP_STEPS $s] < 0} { return 1 }
    set f [open done/$s]; set n [string trim [read $f]]; close $f
    return [expr {[file exists $s.dcp] && $n eq [file size $s.dcp]}]
}
set todo {}
set last ""
foreach s $ALL_STEPS {
    if {[llength $todo] == 0 && [marker_ok $s]} { if {[lsearch $DCP_STEPS $s] >= 0} { set last $s } } else { lappend todo $s }
}
if {[llength $todo] == 0} { st_set state done; st_write; puts "RD_FLOW nothing to do"; exit 0 }
if {$last ne ""} {
    puts "RD_FLOW resume after $last: open $last.dcp"
    open_checkpoint $last.dcp
} elseif {$CFG(from_dcp) ne ""} {
    puts "RD_FLOW from routed checkpoint: open $CFG(from_dcp)"
    open_checkpoint $CFG(from_dcp)
    if {$CFG(reroute)} {
        # source dcp metrics only under reroute_from: wns / verdict / unrouted come from the rerouted checkpoint
        lassign [route_counts] u e
        st_set reroute_from "wns [timing_wns] whs [timing_whs] unrouted $u route_errors $e"
    } else {
        st_metrics postroute
    }
}
foreach s $todo {
    st_set step $s state running started_$s [clock format [clock seconds] -format {%Y-%m-%d %H:%M:%S}]
    st_write
    set t0 [clock seconds]
    if {[catch {step_$s} err]} {
        st_set state "error in $s: [string range [string map {"\n" " "} $err] 0 200]"
        st_write
        puts "RD_FLOW ERROR $s: $err"
        exit 1
    }
    if {[lsearch $DCP_STEPS $s] >= 0} {
        write_checkpoint -force $s.dcp
        st_metrics $s
    }
    set f [open done/$s w]
    if {[lsearch $DCP_STEPS $s] >= 0} { puts -nonewline $f [file size $s.dcp] }
    close $f
    st_set min_$s [expr {([clock seconds] - $t0 + 59) / 60}] state "done $s"
    st_write
    puts "RD_DONE $s"
    if {[info exists ::env(RD_STOP_AFTER)] && $::env(RD_STOP_AFTER) eq $s} { st_set state "stopped after $s"; st_write; exit 0 }
}
st_set state done
st_write
puts "RD_FLOW complete"
