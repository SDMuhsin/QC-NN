# PrimeTime sign-off of the routed column block qb_col_blk at one corner (results/r5a.md): the generic block sign-off
# signoff/pt/blk.tcl with the column's hooks.  IO budget blocks/col/io_budget.tcl.  Column classes: act -> reg, act ->
# act_o (feedthrough), north in -> reg, south in -> reg, reg -> south out, hold act -> act_o, the feedthrough delay; act
# feedthrough setup (dont_touch QB5_FT cells, act_o load, the act drive model at its fixed point with the drive delay
# cancelled, R138); noise on that same state (the timing state is the noise state: every act port has its QB5_FT driving
# cell, blk.tcl's default) with the act load pins as their own line and gate (act_noise); the act-input record
# out/act_in_<corner>.txt (head; common/act_chain.tcl), column 0's act[b] assumptions the act source is held to.
set ::QB_BLK_IO_BUDGET [file normalize $::env(QC_FLOW)/../../qc18bacc/asic/flow/blocks/col/io_budget.tcl]
# qb5_act_noise: {violators text unanalysed} of the act load pins on the QB5_FT driver (hook stages
# noise / noise_count), in both regions.  Detailed noise analysis of every net (signoff/pt/common.tcl qb_pt_noise_detail), so each act
# load pin on a net with an aggressor has its bump: R100 [M] col s96b ss (r94 copy) in the default analysis type
# (violators), PrimeTime analysed none of the 9214 act load pins on coupled nets (NOISE-015 "not analyzed for detailed
# noise analysis": a net it deems unable to violate), r94 / r97 0 analysed in 6 of 9 corners, and the gate counted
# violators among 0 pins.  The design's noise gate (qb_pt_si_checks, before) stays in the default type, as the ECO's
# noise count.  act_noise_unanalysed = act load pins on nets with an aggressor and no bump, or with an unexpected slack
# (qb_pt_noise_kind, R130) (must be 0): 0 analysed passes only when no act net has an aggressor
proc qb5_act_noise {} {
    set A [get_pins -leaf -of_objects [get_nets -of_objects [get_ports {act[*]}]] -filter "direction==in"]
    return [qb_pt_noise_detail [list above_low $A below_high $A]]
}
proc qb_blk_hook {stage args} {
    switch $stage {
        setup {
            # (the act driving cell QB5_FT of qb5_io_apply, replaced by the act drive model below, R138)
            # feedthroughs: each act_o driven by one QB5_FT cell (error otherwise), cells and act_o nets dont_touch as in
            # ICC2 init (the DMSA ECO neither resizes nor re-buffers them)
            set_dont_touch [qb5_ft_cells] true
            set_dont_touch [get_nets -of_objects [get_ports {act_o[*]}]] true
            # act_o load = this block's own act[b] net (next column's act pin), per bit, on the routed SPEF (kept for the
            # act-input record, head)
            set ::QB5_ACT_CAPS [qb5_io_caps act {apply {p {get_attribute [get_nets -of_objects $p] total_capacitance_max}}}]
            qb5_io_load act_o $::QB5_ACT_CAPS
            update_timing
            # act[b] drive model (io_budget.tcl qb5_io_drv_fix, R138): the own act_o[b] QB5_FT with the act chain's bounds
            # on its own input slew and act_o[b] wire (common/act_chain.tcl qb_act_drive_bounds), iterated to its fixed
            # point, drive delay cancelled per bit / edge / min-max (one path per bit: act[b] -> act_o[b]) and gated
            set ::QB5_DRV_RES [qb5_io_drv_fix act act_o act_o [qb_act_drive_bounds]]
        }
        tcq { return [format " act_min_input_delay_ns %.4f (Le + QC_ACT_HOLD_HUB)" [qb_act_earliest $::Le]] }
        head {
            puts [lindex $args 0] [format "act_drive QB5_FT input slew min %s / max %s x own, port load max %s x own act_o wire per bit, fixed-point residual %.5f ns, cancellation residual %.6f ns" {*}[qb_act_drive_bounds] {*}$::QB5_DRV_RES]
            # the act-input record of this corner (common/act_chain.tcl; the act source's load and gates): the act[b] load
            # and the drive model's bounds of the final timing state (io_budget.tcl ::QB5_IO_DRV(act)), the act driver
            # model QB5_FT; common/block.sh BLK_PT_OUT puts it in the post step's content chain
            set f $::dir/out/act_in_$::corner.txt
            set st [dict create run [file normalize $::dir] commit [qb_act_in_commit] step post corner $::corner \
                label [string trim [read [set lf [open $::dir/out/label.txt]]]][close $lf]]
            lassign $::QB5_IO_DRV(act) bd m
            lassign $bd lo hi cf
            foreach {b v} $m { set M($b) $v }
            set bits {}
            foreach {b c} $::QB5_ACT_CAPS {
                lassign $M($b) cell pin rM fM rm fm cw
                if {"$cell $pin" ne $::QB5_FT} { error "col_blk: act\[$b\] drive model $cell/$pin, not [join $::QB5_FT /]" }
                lappend bits $b [list $c [expr {$hi * $rM}] [expr {$hi * $fM}] [expr {$lo * $rm}] [expr {$lo * $fm}] [expr {$cf * $cw}]]
            }
            set o [open $f w]; puts $o [qb_act_in_text $st $::QB5_FT $bits]; close $o
            puts [lindex $args 0] "act_input_record $f [dict get $st commit] label [dict get $st label] bits [expr {[llength $bits] / 2}] driver [join $::QB5_FT /]"
        }
        max {
            set regs [lindex $args 0]
            return [list \
                act2reg   [list -from [get_ports {act[*]}] -to $regs] \
                act2act_o [list -from [get_ports {act[*]}] -to [get_ports {act_o[*]}]] \
                north2reg [list -from [get_ports {cd[*] ctl[*] t2[*]}]] \
                south2reg [list -from [get_ports {pf[*] pw[*] p_ld w_ld s_rd[*] w_r[*] f_vld f_src f_sh w_vld w_sh}]] \
                reg2south [list -to [get_ports {f_y[*] f_b[*] w_y[*] w_b[*] f_vld_o w_vld_o b2[*] b2_vld}]]]
        }
        hold {
            # (hold act -> reg, R138: the act drive model's min analysis moves it, [M] R138 study C2 r136 wcl -3.2 ps)
            return [list hold_act2act_o [list -from [get_ports {act[*]}] -to [get_ports {act_o[*]}]] \
                hold_act2reg [list -from [get_ports {act[*]}] -to [lindex $args 0]]]
        }
        lines {
            # feedthrough delay act -> act_o (no IO delays): max / min over the 4608 bits
            set fh [lindex $args 0]
            set ft [get_timing_paths -delay_type max -max_paths 1 -from [get_ports {act[*]}] -to [get_ports {act_o[*]}]]
            set ftn [get_timing_paths -delay_type min -max_paths 1 -from [get_ports {act[*]}] -to [get_ports {act_o[*]}]]
            # (the act input -max / -min of the budget: common/act_chain.tcl qb_act_in_max / qb_act_earliest, R118)
            set ain [qb_act_in_max $::per [qb5_act_smax $::per $::L]]; set ainm [qb_act_earliest $::Le]
            if {[sizeof_collection $ft]} { puts $fh [format "feedthrough_delay_ns max %.3f min %.3f (budget %.3f = %g P)" \
                [expr {[get_attribute $ft arrival] - $ain}] [expr {[get_attribute $ftn arrival] - $ainm}] [expr {$::QB5_ACT_FT * $::per}] $::QB5_ACT_FT] }
        }
        paths {
            lassign $args r pd
            qb_pt_paths ${r}_ft.rpt [list -max_paths 3 -from [get_ports {act[*]}] -to [get_ports {act_o[*]}] {*}$pd] \
                [list -delay_type min -max_paths 3 -from [get_ports {act[*]}] -to [get_ports {act_o[*]}] {*}$pd]
        }
        noise {
            set fh [lindex $args 0]
            lassign [qb5_act_noise] an at un
            puts $fh "act_noise analysis_type all: $at"
            puts "QB_PT_SIGNOFF act_noise $an act_noise_unanalysed $un"
        }
        noise_count {
            # the ECO's pre-fix record (signoff/pt/drv_eco.tcl qb_eco_signoff_noise_count, R103: it returns to the
            # default analysis type after it): the same counts
            lassign [qb5_act_noise] an at un
            return "act_noise $an act_noise_unanalysed $un"
        }
        default { error "qb_blk_hook: unknown stage $stage" }
    }
}
source [file normalize $::env(QC_FLOW)/../../qc18bacc/asic/flow/signoff/pt/blk.tcl]
