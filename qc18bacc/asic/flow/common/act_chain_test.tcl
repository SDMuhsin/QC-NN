# Seeded-fault tests of the act-input record and judge (common/act_chain.tcl qb_act_in_text / _parse / _judge, R138 drive
# model; R135's window tests carried over to the driver input slews), and of the drive-delay cancellation gate
# (blocks/col/io_budget.tcl qb5_io_drv_resid / qb5_io_drv_gate, qb5_pnr_per, qb5_class_in_delays, qb5_drv_in_pick, qb5_drv_cell_args, qb5_io_drv_diff; their tool-free part).  No tool needed:
#   tclsh qc18bacc/asic/flow/common/act_chain_test.tcl        prints PASS / FAIL per case and "TESTS <n> failures <f>"; exit 1 on a failure
set here [file dirname [file normalize [info script]]]
source [file join $here act_chain.tcl]
# the cancellation procs without a tool: io_budget.tcl's top level defines procs and constants only
source [file join $here .. blocks col io_budget.tcl]
set fails 0; set n 0
proc check {name cond} { global fails n; incr n; if {$cond} { puts "PASS $name" } else { puts "FAIL $name"; incr fails } }
proc err {script} { expr {[catch {uplevel 1 $script} e] ? $e : ""} }
set st {run /r commit none step post label eco2 corner ss}
# record: own feedthrough input slew S per bit {rise_max fall_max rise_min fall_min}, own act_o wire W; bounds as the
# column writes them (signoff/pt/col_blk.tcl head)
lassign [qb_act_drive_bounds] lo hi cf
check "limits bounds = 0.14 1.15 1.0" [expr {$lo == 0.14 && $hi == 1.15 && $cf == 1.0}]
set S {0 {0.10 0.08 0.09 0.07} 1 {0.20 0.16 0.19 0.15}}
set W {0 0.020 1 0.040}
set bits {}
foreach {b s} $S {
    lassign $s rM fM rm fm
    lappend bits $b [list 0.05 [expr {$hi*$rM}] [expr {$hi*$fM}] [expr {$lo*$rm}] [expr {$lo*$fm}] [expr {$cf*[dict get $W $b]}]]
}
set txt [qb_act_in_text $st {BUFFD4 Z} $bits]
puts [lindex [split $txt \n] 0]
set rec [qb_act_in_parse $txt]
check "parse drive bounds" [expr {[dict get $rec drive] eq {0.14 1.15 1.0}}]
check "parse driver" [expr {[dict get $rec driver] eq {BUFFD4 Z}}]
# measured act source drive: {cell pin rise_max fall_max rise_min fall_min wire}
proc judge {d0 d1} { global rec; qb_act_in_judge $rec [list 0 $d0 1 $d1] }
set ok0 {BUFFD4 Z 0.10 0.08 0.02 0.015 0.019}; set ok1 {BUFFD4 Z 0.20 0.16 0.19 0.15 0.040}
lassign [judge $ok0 $ok1] nd ns nw w
check "inside bounds passes ($w)" [expr {$nd == 0 && $ns == 0 && $nw == 0}]
# exactly at the bounds (record's 6 decimals) passes
lassign [judge [list BUFFD4 Z [expr {$hi*0.10}] [expr {$hi*0.08}] [expr {$lo*0.09}] [expr {$lo*0.07}] 0.020] $ok1] nd ns nw w
check "at bounds passes" [expr {$ns == 0 && $nw == 0}]
# driver input slew below the lower bound: each of the four fields
foreach i {2 3 4 5} lb [list [expr {$lo*0.09}] [expr {$lo*0.07}] [expr {$lo*0.09}] [expr {$lo*0.07}]] {
    set d $ok0; lset d $i [expr {$lb - 0.000002}]
    lassign [judge $d $ok1] nd ns nw w
    check "slew below lower bound, field $i fails ($w)" [expr {$ns == 1 && $nd == 0 && $nw == 0}]
}
# driver input slew above the upper bound: each of the four fields
foreach i {2 3 4 5} ub [list [expr {$hi*0.10}] [expr {$hi*0.08}] [expr {$hi*0.10}] [expr {$hi*0.08}]] {
    set d $ok0; lset d $i [expr {$ub + 0.000002}]
    lassign [judge $d $ok1] nd ns nw w
    check "slew above upper bound, field $i fails ($w)" [expr {$ns == 1 && $nd == 0 && $nw == 0}]
}
# port wire capacitance above the bound
set d $ok1; lset d 6 0.040002
lassign [judge $ok0 $d] nd ns nw w
check "port wire C above the bound fails ($w)" [expr {$nw == 1 && $nd == 0 && $ns == 0}]
# a shorter wire passes (only an upper bound)
set d $ok1; lset d 6 0.001
lassign [judge $ok0 $d] nd ns nw w
check "port wire C below the bound passes" [expr {$nw == 0}]
# wrong driver cell / pin
set d $ok0; lset d 0 BUFFD2
lassign [judge $d $ok1] nd ns nw w
check "wrong driver cell fails ($w)" [expr {$nd == 1 && $ns == 0 && $nw == 0}]
set d $ok0; lset d 1 ZN
lassign [judge $d $ok1] nd ns nw w
check "wrong driver pin fails" [expr {$nd == 1}]
# bit sets differ: error
check "missing bit is an error" [string match "*bits of the drive*" [err { qb_act_in_judge $rec [list 0 $ok0] }]]
# old-format records: the R135 window header and the pre-R135 header are malformed
set r135 [regsub { drive \S+ \S+ \S+} $txt { window 0.14 1.15}]
set e [err { qb_act_in_parse $r135 }]
check "R135 window record fails: $e" [string match "*malformed*" $e]
set e [err { qb_act_in_parse [regsub { drive \S+ \S+ \S+} $txt {}] }]
check "record without drive bounds fails" [string match "*malformed*" $e]
# R135 bit lines (5 values) under a drive header: malformed line
set l5 [join [list [lindex [split $txt \n] 0] "0 0.050000 0.115000 0.092000 0.014000 0.011200" "1 0.050000 0.230000 0.184000 0.028000 0.022400"] \n]
check "5-value bit line fails" [string match "*6 values*" [err { qb_act_in_parse $l5 }]]
# other bounds: stale
check "record with drive 1 1 1 fails" [string match "*stale*" [err { qb_act_in_parse [regsub { drive \S+ \S+ \S+} $txt { drive 1 1 1}] }]]
set ::env(QB_ACT_TRAN_LO) 0.2
check "QB_ACT_TRAN_LO override -> stale" [string match "*stale*" [err { qb_act_in_parse $txt }]]
unset ::env(QB_ACT_TRAN_LO)
set ::env(QB_ACT_LOAD_HI) 1.1
check "QB_ACT_LOAD_HI override -> stale" [string match "*stale*" [err { qb_act_in_parse $txt }]]
unset ::env(QB_ACT_LOAD_HI)
# min slew above the max of its edge: malformed
check "min slew above max fails" [string match "*min slew above*" [err {
    qb_act_in_parse [join [lreplace [split $txt \n] 1 1 "0 0.050000 0.010000 0.092000 0.014000 0.011200 0.02"] \n] }]]
# invalid bounds
set ::env(QB_ACT_TRAN_HI) 0.9
check "HI < 1 rejected" [string match "*not 0 < LO*" [err { qb_act_drive_bounds }]]
unset ::env(QB_ACT_TRAN_HI)
set ::env(QB_ACT_LOAD_HI) 0.9
check "LOAD_HI < 1 rejected" [string match "*LOAD_HI >= 1*" [err { qb_act_drive_bounds }]]
unset ::env(QB_ACT_LOAD_HI)
# cancellation residual and gate (qb5_io_drv_resid / qb5_io_drv_gate): {<edge><type> {b {input_delay drive_delay}}}
set bud {4.0 0.7}
set dl [dict create risemax {0 {3.95 0.05} 1 {3.90 0.10}} fallmin {0 {0.68 0.02}}]
set r [qb5_io_drv_resid $dl $bud]
check "exact cancellation residual 0 ($r)" [expr {$r < 1e-12}]
check "gate passes at 0" [expr {[err { qb5_io_drv_gate act $r }] eq ""}]
dict set dl fallmin 0 {0.68 0.020011}
set r [qb5_io_drv_resid $dl $bud]
check "residual 1.1e-5 measured ([format %.7f $r])" [expr {abs($r - 1.1e-5) < 1e-9}]
check "gate fails above 1e-5" [string match "*not cancelled*" [err { qb5_io_drv_gate act $r }]]
dict set dl fallmin 0 {0.68 0.020009}
check "gate passes at 0.9e-5" [expr {[err { qb5_io_drv_gate act [qb5_io_drv_resid $dl $bud] }] eq ""}]
# P&R period of the ICC2 budget (qb5_pnr_per, R1): the session's period, an error when QB_PNR_PERIOD differs
check "pnr period equal passes" [expr {[qb5_pnr_per 2.5 2.5] == 2.5}]
check "pnr period env differs fails" [string match "*!= QB_PNR_PERIOD*" [err { qb5_pnr_per 2.5 2.6 }]]
check "pnr period env unset fails" [string match "*!= QB_PNR_PERIOD*" [err { qb5_pnr_per 2.5 {} }]]
check "pnr period two clock periods fail" [string match "*!= QB_PNR_PERIOD*" [err { qb5_pnr_per {2.5 5.0} 2.5 }]]
check "pnr period no clock fails" [string match "*!= QB_PNR_PERIOD*" [err { qb5_pnr_per {} 2.5 }]]
# budget class of a chain input (qb5_class_in_delays): a one-pattern class and a pattern inside a multi-pattern class
set l "set_input_delay -max 1.2 -clock qb_clk \[get_ports {act\[*\]}\]\nset_input_delay -min 0.3 -clock qb_clk \[get_ports {act\[*\]}\]
set_input_delay -max 0.75 -clock qb_clk \[get_ports {x\[*\] m\[*\] vld}\]\nset_input_delay -min 0.04 -clock qb_clk \[get_ports {x\[*\] m\[*\] vld}\]"
check "class delays act" [expr {[qb5_class_in_delays $l act] eq {1.2 0.3}}]
check "class delays x in a multi-pattern class" [expr {[qb5_class_in_delays $l x] eq {0.75 0.04}}]
check "class delays: no class fails" [string match "*0 'set_input_delay -max*" [err { qb5_class_in_delays $l y }]]
check "class delays: act_o is not act" [string match "*0 'set_input_delay*" [err { qb5_class_in_delays $l act_o }]]
# driver input pin of the drive model (qb5_drv_in_pick): one signal input; a sequential driver's clock pin; else an error
check "drv pin buffer" [expr {[qb5_drv_in_pick u1 false {{u1/I false}}] eq "u1/I"}]
check "drv pin flop -> clock pin" [expr {[qb5_drv_in_pick r1 true {{r1/D false} {r1/CP true}}] eq "r1/CP"}]
check "drv pin combinational 2 inputs fails" [string match "*combinational*2 signal input pins*" [err { qb5_drv_in_pick g1 false {{g1/A1 false} {g1/A2 false}} }]]
check "drv pin sequential without clock pin fails" [string match "*sequential, 0 clock pins*" [err { qb5_drv_in_pick r2 true {{r2/D false} {r2/E false}} }]]
check "drv pin no input fails" [string match "*0 signal input pins*" [err { qb5_drv_in_pick t1 false {} }]]
# driving cell options (qb5_drv_cell_args): -from_pin and -pin always given; per-check slews scaled; no from pin = error
set v {DFQD1 Q 0.10 0.08 0.09 0.07 0.002 CP}
set a [qb5_drv_cell_args $v 0.5 2.0]
check "drv args max: from_pin CP, pin Q, HI slews" [expr {[dict get $a max] eq {-lib_cell DFQD1 -from_pin CP -pin Q -input_transition_rise 0.2 -input_transition_fall 0.16 -no_design_rule}}]
check "drv args min: LO slews" [expr {[dict get $a min] eq {-lib_cell DFQD1 -from_pin CP -pin Q -input_transition_rise 0.045 -input_transition_fall 0.035 -no_design_rule}}]
check "drv args without from pin fails" [string match "*without a from pin*" [err { qb5_drv_cell_args [lrange $v 0 6] 1 1 }]]
# record diff (qb5_io_drv_diff): slews / wire only; a changed from pin is a changed driver
check "drv diff slews" [expr {abs([qb5_io_drv_diff [list 0 $v] [list 0 [lreplace $v 2 2 0.13]]] - 0.03) < 1e-12}]
check "drv diff from pin change fails" [string match "*CP -> *D*" [err { qb5_io_drv_diff [list 0 $v] [list 0 [lreplace $v 7 7 D]] }]]
puts "TESTS $n failures $fails"
exit [expr {$fails != 0}]
