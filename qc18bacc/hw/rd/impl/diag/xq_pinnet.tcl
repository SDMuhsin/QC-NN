# xq_pinnet.tcl : read-only routed-DCP query of the SAIF "real X" rd_rst replica nets (no write_checkpoint, no design changes).
# usage: vivado -mode batch -source xq_pinnet.tcl -tclargs <postroute.dcp> <out_dir> <tag> <netlist.txt> [pin|net]
# mode pin (default): query the net on the hier pin of that name; mode net: query the hier net of that name.
# netlist.txt: one u_rst hier pin name per line (funcsim names, as in power_saif_xnets.rpt).
# Per name: hier pin -> net segments, flat net, leaf driver (cell/ref/pin, INIT); driver LUT's input nets and their drivers
# (+ that driver flop's inputs); every leaf load (cell/ref/pin) and, for every load cell, the driver of every input pin.
lassign $argv dcp out tag nl mode
if {$mode eq ""} { set mode pin }
file mkdir $out
open_checkpoint $dcp
set fo [open [file join $out xq10_$tag.txt] w]
proc P {args} { global fo; puts $fo [join $args " "]; flush $fo }
proc leafinfo {p} {
    set c [get_cells -quiet -of_objects $p]
    return "[get_property NAME $p] ref=[get_property REF_NAME $c] pin=[get_property REF_PIN_NAME $p]"
}
proc drvof {n} {
    set flat [get_nets -quiet -top_net_of_hierarchical_group $n]
    set d [get_pins -quiet -leaf -of_objects $flat -filter {DIRECTION == OUT}]
    if {[llength $d] == 0} { return "flat=[get_property NAME $flat] type=[get_property TYPE $flat] driver=NONE" }
    return "flat=[get_property NAME $flat] type=[get_property TYPE $flat] driver=[leafinfo [lindex $d 0]]"
}
proc cellinputs {c ind} {
    P "${ind}CELL [get_property NAME $c] ref=[get_property REF_NAME $c] INIT=[get_property -quiet INIT $c] IS_R_INVERTED=[get_property -quiet IS_R_INVERTED $c] IS_CLR_INVERTED=[get_property -quiet IS_CLR_INVERTED $c]"
    foreach p [get_pins -quiet -of_objects $c -filter {DIRECTION == IN}] {
        set n [get_nets -quiet -of_objects $p]
        if {[llength $n] == 0} { P "${ind}  [get_property REF_PIN_NAME $p]: UNCONNECTED"; continue }
        P "${ind}  [get_property REF_PIN_NAME $p]: [drvof $n]"
    }
}
set f [open $nl r]; set names [split [string trim [read $f]] "\n"]; close $f
P "=== $tag $dcp"
foreach nm $names {
    set nm [string trim $nm]
    if {$nm eq ""} continue
    P "##### $nm"
    set p [get_pins -quiet $nm]
    set pn [expr {[llength $p] ? [get_nets -quiet -of_objects $p] : {}}]
    set p_in [expr {[llength $p] ? [get_nets -quiet -boundary_type lower -of_objects $p] : {}}]
    P "  hierpin found=[llength $p] outer-net=[get_property -quiet NAME $pn] inner-net=[get_property -quiet NAME $p_in]"
    # mode net: the hier net of that name (what the SAIF classifier resolved); mode pin: the hier pin's net
    if {$mode eq "net"} { set n [get_nets -quiet $nm] } else { set n $pn }
    if {[llength $n] == 0} { P "  NET NOT FOUND (mode $mode)"; continue }
    set n [lindex $n 0]
    set flat [get_nets -quiet -top_net_of_hierarchical_group $n]
    P "  net=[get_property NAME $n] flat=[get_property NAME $flat] type=[get_property TYPE $flat] route=[get_property -quiet ROUTE_STATUS $flat]"
    P "  segments: [join [get_property NAME [get_nets -quiet -segments $n]] { }]"
    set drv [get_pins -quiet -leaf -of_objects $flat -filter {DIRECTION == OUT}]
    if {[llength $drv] == 0} { P "  DRIVER: NONE" }
    foreach d $drv {
        P "  DRIVER: [leafinfo $d]"
        set dc [get_cells -of_objects $d]
        cellinputs $dc "    "
        foreach ip [get_pins -quiet -of_objects $dc -filter {DIRECTION == IN}] {
            set inet [get_nets -quiet -of_objects $ip]
            if {[llength $inet] == 0} continue
            set iflat [get_nets -quiet -top_net_of_hierarchical_group $inet]
            set idrv [get_pins -quiet -leaf -of_objects $iflat -filter {DIRECTION == OUT}]
            foreach id $idrv { cellinputs [get_cells -of_objects $id] "      src " }
            P "      src-net fanout: [llength [get_pins -quiet -leaf -of_objects $iflat -filter {DIRECTION == IN}]]"
        }
    }
    set lds [get_pins -quiet -leaf -of_objects $flat -filter {DIRECTION == IN}]
    P "  LEAF LOADS: [llength $lds]"
    foreach l $lds { P "    LOAD: [leafinfo $l]" }
    foreach c [lsort -unique [get_cells -quiet -of_objects $lds]] { cellinputs $c "    " }
}
close $fo
report_drc -checks [get_drc_checks -quiet {NDRV-*}] -file [file join $out drc_ndrv_$tag.rpt]
