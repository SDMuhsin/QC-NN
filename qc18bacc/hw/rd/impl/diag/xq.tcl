# xq.tcl : read-only X-net diagnosis on a routed DCP (no write_checkpoint, no design changes).
# usage: vivado -mode batch -source xq.tcl -tclargs <postroute.dcp> <out_dir> <tag>
# For each queried object (hier pin / net / cell) report: segment nets, flat net, leaf driver pin(s), every leaf load pin
# (cell, REF_NAME, REF_PIN_NAME); for the rowg[0] flop of engine u_b3/u_c2 and the reset loads of the ctl_19 / g_e[17] nets the
# driver of every input pin; per hierarchy, every leaf input pin whose flat net has no leaf driver; NDRV DRC; u_rst g_e[10] cells.
lassign $argv dcp out tag
file mkdir $out
open_checkpoint $dcp
set fo [open [file join $out xq_$tag.txt] w]
proc P {args} { global fo; puts $fo [join $args " "]; flush $fo }

proc leafinfo {p} {
    set c [get_cells -quiet -of_objects $p]
    return "[get_property NAME $p] ref=[get_property REF_NAME $c] pin=[get_property REF_PIN_NAME $p]"
}

proc netreport {label net} {
    if {[llength $net] == 0} { P "  $label: NO NET"; return }
    set net [lindex $net 0]
    set flat [get_nets -quiet -top_net_of_hierarchical_group $net]
    P "  $label: net [get_property NAME $net] flat=[get_property NAME $flat] type=[get_property TYPE $flat]"
    P "    segments: [join [get_property NAME [get_nets -quiet -segments $net]] { }]"
    set drv [get_pins -quiet -leaf -of_objects $flat -filter {DIRECTION == OUT}]
    if {[llength $drv] == 0} { P "    DRIVER: NONE" } else { foreach d $drv { P "    DRIVER: [leafinfo $d]" } }
    set lds [get_pins -quiet -leaf -of_objects $flat -filter {DIRECTION == IN}]
    P "    LEAF LOADS: [llength $lds]"
    foreach l $lds { P "      LOAD: [leafinfo $l]" }
}

proc findpin {n} {
    set p [get_pins -quiet $n]
    if {[llength $p] == 0} { set p [get_pins -quiet -hier -filter "NAME == \"$n\""] }
    return $p
}
proc findnet {n} {
    set x [get_nets -quiet $n]
    if {[llength $x] == 0} { set x [get_nets -quiet -hier -filter "NAME == \"$n\""] }
    return $x
}
proc findcell {n} {
    set x [get_cells -quiet $n]
    if {[llength $x] == 0} { set x [get_cells -quiet -hier -filter "NAME == \"$n\""] }
    return $x
}

proc cellinputs {cn} {
    set c [findcell $cn]
    if {[llength $c] == 0} { P "CELL $cn: NOT FOUND"; return }
    P "CELL $cn ref=[get_property REF_NAME $c] INIT=[get_property -quiet INIT $c] IS_R_INVERTED=[get_property -quiet IS_R_INVERTED $c]"
    foreach p [get_pins -of_objects $c -filter {DIRECTION == IN}] {
        set n [get_nets -quiet -of_objects $p]
        if {[llength $n] == 0} { P "  [get_property REF_PIN_NAME $p]: UNCONNECTED"; continue }
        set flat [get_nets -quiet -top_net_of_hierarchical_group $n]
        set drv [get_pins -quiet -leaf -of_objects $flat -filter {DIRECTION == OUT}]
        set d [expr {[llength $drv] ? [leafinfo [lindex $drv 0]] : "NONE"}]
        P "  [get_property REF_PIN_NAME $p]: net=[get_property NAME $n] flat=[get_property NAME $flat] type=[get_property TYPE $flat] driver=$d"
    }
}

# 1. the reported X nets, by hier pin and by top net name (funcsim names; absent in the DCP is itself a finding)
P "=== $tag $dcp"
foreach n {u_rst/g_e[10].q_reg_rep__24_0 u_b3/cz_reg u_b3/u_c2/rowg_reg[0] u_b3/u_c2/u_eng/rowg_reg[0]
           u_b3/u_c2/u_eng/u_win/rowg_reg[0] u_b3/u_c2/u_eng/u_win/u_lb/rowg_reg[0]_0 u_b3/u_c2/u_eng/u_win/u_lb/D[0]
           u_rst/g_e[17].q_reg_rep__6_0[0] u_rst/lopt_10 u_rst/ctl_19[0] u_rst/lopt_1 u_b6/ctl_17[0] u_b6/lopt u_b6/lopt_5} {
    set p [findpin $n]
    if {[llength $p] == 0} { P "PIN $n: NOT FOUND"; continue }
    P "PIN $n"
    netreport $n [get_nets -quiet -of_objects $p]
}
foreach n {u_rst_n_38 u_rst_n_308 lopt_1 lopt_10 u_c2/u_win/ctl[15] u_b3/u_c2/u_eng/u_win/rowg_reg_0_sn_1} {
    P "NET $n"
    netreport $n [findnet $n]
}

# 2. the rowg[0] flop of engine u_b3/u_c2 and its D LUT: driver of every input pin (who actually resets rowg[0])
foreach cn {u_b3/u_c2/u_eng/u_win/u_lb/rowg_reg[0] u_b3/u_c2/u_eng/u_win/u_lb/rowg[0]_i_1__7 u_b3/u_c2/u_eng/u_win/u_lb/rowg_reg[1]} {
    cellinputs $cn
}
set lb [findcell u_b3/u_c2/u_eng/u_win/u_lb]
if {[llength $lb]} {
    foreach c [get_cells -quiet -hier -filter "NAME =~ u_b3/u_c2/u_eng/u_win/u_lb/rowg* && IS_PRIMITIVE"] { P "lb cell: [get_property NAME $c] [get_property REF_NAME $c]" }
}
# reset loads named in the funcsim lopt paths
foreach cn {u_b6/u_c2/u_col/g_in[0].iwe_reg[1][2] u_b6/u_c1/u_lane/u_lq/g_sel[0].tvl_reg} { cellinputs $cn }

# 3. u_rst engine 9 / 10 / 17 / 19 flops: name, ref, fanout of output net
foreach e {9 10 17 19} {
    set cs [get_cells -quiet -hier -filter "NAME =~ u_rst/g_e\[$e\].* && IS_PRIMITIVE"]
    P "u_rst g_e\[$e\] primitives: [llength $cs]"
    foreach c $cs {
        set o [get_pins -quiet -of_objects $c -filter {DIRECTION == OUT}]
        set fl [get_nets -quiet -top_net_of_hierarchical_group [get_nets -quiet -of_objects $o]]
        P "  [get_property NAME $c] [get_property REF_NAME $c] loads=[llength [get_pins -quiet -leaf -of_objects $fl -filter {DIRECTION == IN}]]"
    }
}

# 4. per hierarchy: every leaf input pin whose flat net has no leaf driver (undriven input)
foreach h {u_b3/u_c2/u_eng/u_win u_b6/u_c2/u_col u_b6/u_c1/u_lane/u_lq u_rst} {
    set pins [get_pins -quiet -of_objects [get_cells -quiet -hier -filter "NAME =~ $h/* && IS_PRIMITIVE"] -filter {DIRECTION == IN}]
    set bad 0
    foreach p $pins {
        set n [get_nets -quiet -of_objects $p]
        if {[llength $n] == 0} { P "  UNCONNECTED-IN [leafinfo $p]"; incr bad; continue }
        set flat [get_nets -quiet -top_net_of_hierarchical_group $n]
        if {[llength [get_pins -quiet -leaf -of_objects $flat -filter {DIRECTION == OUT}]] == 0 && [get_property TYPE $flat] ni {GROUND POWER}} {
            P "  UNDRIVEN-IN [leafinfo $p] net=[get_property NAME $flat]"; incr bad
        }
    }
    P "HIER $h: input pins [llength $pins], undriven/unconnected $bad"
}
close $fo

# 5. whole-design driverless-net DRC
report_drc -checks [get_drc_checks -quiet {NDRV-*}] -file [file join $out drc_ndrv_$tag.rpt]
