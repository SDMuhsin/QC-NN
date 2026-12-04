# Non-project Vivado flow of qb_chip, out of context (no package pins); called by run.sh in the run directory.
#   QB_FPGA_STEP   synth: sources (srcs.tcl: QB_DEFS, QB_SRCS) -> synth.dcp + rpt/synth_*
#                  impl:  synth.dcp -> opt / place / phys_opt / route / phys_opt -> route.dcp + rpt/route_*
#                  netlist: route.dcp -> qb_chip_funcsim.v (functional simulation netlist of the routed design, UNISIM primitives)
#                  power: QB_FPGA_DCP (route.dcp, must be fully routed) -> report_power vectorless, rpt/power_vectorless.rpt; with QB_FPGA_SAIF
#                         (saif_prep of run.sh) read_saif -strip_path QB_FPGA_SAIF_STRIP -> rpt/power_saif*
#   QB_FPGA_PART   part (synth);  QB_FPGA_PERIOD  clock period, ns;  QB_FPGA_IO  port path budget / period;  QB_FPGA_XDC  clk.xdc
#   QB_FPGA_FLOOR  impl floorplan: off | pe (floor_pe.tcl: one non-exclusive pblock per PE, after link, before opt / place;
#                  QB_FPGA_FLOOR / QB_FPGA_FLOOR_UTIL lines)
#   QB_FPGA_JOBS   threads
# Every step ends with QB_FPGA_DONE <step> or exits non-zero.
set step $::env(QB_FPGA_STEP)
set qb_here [file dirname [file normalize [info script]]]
set_param general.maxThreads $::env(QB_FPGA_JOBS)
file mkdir rpt

# summary lines of the checks the track requires (grep QB_FPGA_ in the log; the route ones gate impl: run.sh impl_gate);
# every value parsed from a report or queried must be found (qb_re / no timing path: error, never a default)
proc qb_re {re s what} {
    if {![regexp $re $s -> v]} { error "QB_FPGA: no '$what' in the report" }
    return $v
}
# WPWS (worst pulse width slack) of the Design Timing Summary of rpt/<tag>_timing.rpt: the 9th number of the row below the
# WNS(ns) header and its rule
proc qb_wpws {tag} {
    set f [open rpt/${tag}_timing.rpt]; set t [read $f]; close $f
    set l [split $t \n]; set i [lsearch -glob $l {*WNS(ns)*WPWS(ns)*}]
    set v [lindex [lindex $l [expr {$i + 2}]] 8]
    if {$i < 0 || ![string is double -strict $v]} { error "QB_FPGA: no WPWS in the Design Timing Summary of rpt/${tag}_timing.rpt" }
    return $v
}
proc qb_checks {tag} {
    set f [open rpt/${tag}_check_timing.rpt]; set ct [read $f]; close $f
    set l "QB_FPGA_CHECK_TIMING $tag"
    foreach k {no_clock constant_clock pulse_width_clock unconstrained_internal_endpoints loops latch_loops multiple_clock
               generated_clocks no_input_delay no_output_delay partial_input_delay partial_output_delay} {
        append l " $k [qb_re "checking $k \\((\\d+)\\)" $ct $k]"
    }
    # unexpandable_clocks: a category of some Vivado versions only (2024.2 does not list it): reported when listed
    if {[regexp {checking unexpandable_clocks \((\d+)\)} $ct -> v]} { append l " unexpandable_clocks $v" }
    puts $l
    puts "QB_FPGA_LATCH $tag [llength [get_cells -quiet -hier -filter {PRIMITIVE_SUBGROUP == latch}]]"
    puts "QB_FPGA_BBOX $tag [llength [get_cells -quiet -hier -filter {IS_BLACKBOX}]]"
    puts "QB_FPGA_WPWS $tag [qb_wpws $tag]"
    foreach {k d} {WNS setup WHS hold} {
        set v [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -$d]]
        if {![string is double -strict $v]} { error "QB_FPGA: no $d timing path (slack '$v')" }
        puts "QB_FPGA_$k $tag $v"
    }
}
proc qb_reports {tag} {
    report_utilization -file rpt/${tag}_util.rpt
    report_utilization -hierarchical -hierarchical_depth 4 -file rpt/${tag}_util_hier.rpt
    report_timing_summary -max_paths 20 -file rpt/${tag}_timing.rpt
    check_timing -verbose -file rpt/${tag}_check_timing.rpt
    report_clocks -file rpt/${tag}_clocks.rpt
}
# qb_route: {unrouted ooc errors} of the loaded design (report_route_status).  unrouted = routable - fully routed + nets
# with gaps.  Out of context, the clock net clk is routed from the HD.CLK_SRC buffer site with placeholder gaps (route
# status PARTIAL): counted apart (ooc 1), by design, when so
proc qb_route {} {
    set rs [report_route_status -return_string]
    foreach {k re} {nrt {routable nets[^:]*:\s*(\d+)} nfr {fully routed nets[^:]*:\s*(\d+)}
                    ngap {explicit gaps[^:]*:\s*(\d+)} nerr {nets with routing errors[^:]*:\s*(\d+)}} {
        set $k [qb_re $re $rs "$k: $re"]
    }
    set ck [get_nets -of [get_ports clk]]
    set ooc [expr {[get_property HD.CLK_SRC [get_ports clk]] ne "" && [get_property ROUTE_STATUS $ck] eq "PARTIAL"}]
    return [list [expr {$nrt - $nfr + $ngap - $ooc}] $ooc $nerr]
}
# report_power -> rpt/power_<mode>.rpt, the summary line and one line per confidence item below High (with its reason);
# nets matched: SAIF mode only (vectorless: -)
proc qb_power {mode} {
    set r [report_power -return_string]
    set f [open rpt/power_${mode}.rpt w]; puts -nonewline $f $r; close $f
    foreach {k re} {tot {Total On-Chip Power \(W\)\s*\|\s*(\S+)} dyn {\| Dynamic \(W\)\s*\|\s*(\S+)}
                    sta {Device Static \(W\)\s*\|\s*(\S+)} conf {\| Confidence Level\s*\|\s*(\S+)}
                    mat {Design Nets Matched\s*\|[^(|]*\((\d+/\d+)\)}} {
        if {$k eq "mat" && $mode ne "saif"} { set $k - } else { set $k [qb_re $re $r "$k: $re"] }
    }
    puts "QB_FPGA_POWER mode=$mode total=$tot dynamic=$dyn static=$sta confidence=$conf matched=$mat"
    foreach {- item lvl why} [regexp -all -inline -line {^\|\s*(\w[^|]*?)\s*\|\s*(Low|Medium)\s*\|\s*([^|\s][^|]*?)\s*\|} $r] {
        puts "QB_FPGA_POWER_CONF $mode $item: $lvl: $why"
    }
}

switch $step {
    synth {
        source srcs.tcl
        read_verilog -sv $QB_SRCS
        read_xdc -unmanaged $::env(QB_FPGA_XDC)
        # keep the RTL's per-PE / per-group register copies (merged otherwise into one driver of up to 34K loads)
        synth_design -top qb_chip -part $::env(QB_FPGA_PART) -mode out_of_context -verilog_define $QB_DEFS \
            -keep_equivalent_registers
        write_checkpoint -force synth.dcp
        qb_reports synth
        report_high_fanout_nets -max_nets 30 -file rpt/synth_fanout.rpt
        report_ram_utilization -detail -file rpt/synth_ram.rpt
        qb_checks synth
    }
    impl {
        open_checkpoint synth.dcp
        reset_timing                                     ;# the impl period / port delays replace those of synth
        read_xdc -unmanaged $::env(QB_FPGA_XDC)
        set floor $::env(QB_FPGA_FLOOR)
        if {$floor eq "pe"} { source $qb_here/floor_pe.tcl; qb_floor_pe } elseif {$floor ne "off"} { error "QB_FPGA_FLOOR: off | pe" }
        # Fanout: synthesis merges the RTL's identical broadcast registers into single drivers of 1K-34K loads, routed
        # across SLRs.  opt_design -hier_fanout_limit replicates drivers above 512 loads along the load hierarchy
        # (where it finds an eligible module: 47 clones on the f0 netlist); phys_opt AggressiveFanoutOpt after
        # place; a post-route phys_opt on the routed critical paths
        opt_design -hier_fanout_limit 512
        place_design
        if {$floor eq "pe"} { qb_floor_util }
        phys_opt_design -directive AggressiveFanoutOpt
        write_checkpoint -force place.dcp
        route_design
        phys_opt_design
        write_checkpoint -force route.dcp
        report_design_analysis -congestion -file rpt/route_congestion.rpt
        qb_reports route
        report_route_status -file rpt/route_status.rpt
        report_drc -file rpt/route_drc.rpt
        report_methodology -file rpt/route_methodology.rpt
        lassign [qb_route] nun ooc nerr
        puts "QB_FPGA_UNROUTED $nun[expr {$ooc ? " (+1 OOC clock net clk by design)" : ""}]"
        puts "QB_FPGA_ROUTE_ERRS $nerr"
        puts "QB_FPGA_DRC_ERRS [llength [get_drc_violations -quiet -filter {SEVERITY == Error}]]"
        qb_checks route
    }
    netlist {
        open_checkpoint route.dcp                        ;# the routed design: what is placed and routed is what the GLS simulates
        write_verilog -mode funcsim -force qb_chip_funcsim.v
    }
    power {
        open_checkpoint $::env(QB_FPGA_DCP)
        set p [get_property PERIOD [get_clocks clk]]
        if {abs($p - $::env(QB_FPGA_PERIOD)) > 1e-6} { error "QB_FPGA_PERIOD $::env(QB_FPGA_PERIOD) != clk period $p of the dcp" }
        lassign [qb_route] nun ooc nerr
        if {$nun != 0 || $nerr != 0} { error "QB_FPGA: $::env(QB_FPGA_DCP) not fully routed: $nun unrouted, $nerr nets with routing errors" }
        qb_power vectorless
        if {$::env(QB_FPGA_SAIF) ne ""} {
            read_saif -strip_path $::env(QB_FPGA_SAIF_STRIP) -out_file rpt/power_saif_unmatched.txt $::env(QB_FPGA_SAIF)
            qb_power saif
        }
    }
    default { error "QB_FPGA_STEP: synth | impl | netlist | power" }
}
puts "QB_FPGA_DONE $step"
