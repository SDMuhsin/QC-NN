# PrimeTime sign-off of the routed act-supply block qb_act2_blk at one corner (blocks/act/run.sh post / eco): the generic
# block sign-off signoff/pt/blk.tcl with the IO budget blocks/act/io_budget.tcl (the column's budget procs on the act
# classes; act[*] the source end of the act chain, common/act_chain.tcl).  Classes beyond blk.tcl's: read data -> reg,
# controls -> reg, reg -> act, reg -> the other outputs, hold reg -> act.  The act[b] port buffers (QB5_FT, synth/
# act_dc_hook.tcl) dont_touch with their nets; the inputs keep the SDC's driving cells, so the timing state is the noise
# state (blk.tcl's default).
# act[b] drives column 0's act[b]: its load is column 0's own act[b] net of this corner, per bit, from the column run's
# act-input record (blocks/act/io_budget.tcl qb7_col_in: one producer, freshness-checked; as ICC2, blocks/act/icc2.cfg
# P(IO_LOAD)), and the session holds act[b] to column 0's assumptions (common/act_chain.tcl qb_act_in_judge; verdict
# opt-in gate act_contract): act_driver = act[b] not driven by exactly the column's act driver model QB5_FT (BUFFD4/Z:
# its timing and noise model of act[b]), act_transition = any of act[b]'s port transitions (rise / fall x max / min)
# outside the column's act[b] input transition window of its edge, [record min, record max] (R135).
set ::QB_BLK_IO_BUDGET [file normalize $::env(QC_FLOW)/../../qc18bacc/flow/blocks/act/io_budget.tcl]
# the leaf driver pins of each act[b] net, {<b> {<cell>/<lib pin> ...} ...}
proc qb7_act_drivers {} {
    set out {}
    foreach_in_collection p [get_ports {act[*]}] {
        regexp {\[(\d+)\]$} [get_object_name $p] -> b
        set d {}
        foreach_in_collection q [get_pins -quiet -leaf -of_objects [get_nets -of_objects $p] -filter "direction==out"] {
            lappend d "[get_attribute [get_cells -of_objects $q] ref_name]/[get_attribute $q lib_pin_name]"
        }
        lappend out $b $d
    }
    return $out
}
proc qb_blk_hook {stage args} {
    switch $stage {
        setup {
            # act[b] port buffers (synth/act_dc_hook.tcl, ICC2 init P(FEEDTHRU)): the act[b] drivers and nets dont_touch as
            # in ICC2 (the DMSA ECO neither resizes nor re-buffers them); what drives act[b] is judged by act_contract (lines)
            set_dont_touch [get_cells -of_objects [get_pins -quiet -leaf -of_objects [get_nets -of_objects [get_ports {act[*]}]] -filter "direction==out"]] true
            set_dont_touch [get_nets -of_objects [get_ports {act[*]}]] true
            set ::QB7_REC [qb7_col_in $::corner]
            qb5_io_load act [qb7_caps $::QB7_REC]
            update_timing
        }
        head {
            set st [dict get $::QB7_REC stamp]
            puts [lindex $args 0] "act_load column 0 act\[b\] net per bit: [dict get $st run] commit [dict get $st commit] label [dict get $st label] (out/act_in_$::corner.txt)"
        }
        max {
            set regs [lindex $args 0]
            return [list \
                rd2reg  [list -from [get_ports {s_q[*] m_q[*]}] -to $regs] \
                ctl2reg [list -from [remove_from_collection [all_inputs] [get_ports {clk s_q[*] m_q[*]}]] -to $regs] \
                reg2act [list -to [get_ports {act[*]}]] \
                reg2out [list -to [remove_from_collection [all_outputs] [get_ports {act[*]}]]]]
        }
        hold { return [list hold_reg2act [list -to [get_ports {act[*]}]]] }
        lines {
            # column 0's act-input assumptions on the final timing state (before the noise checks, blk.tcl)
            lassign [qb_act_in_judge $::QB7_REC [qb7_act_drivers] [qb5_io_tran act]] nd nt w
            puts [lindex $args 0] "act_contract $w"
            puts "QB_PT_SIGNOFF act_driver $nd act_transition $nt"
        }
        tcq - paths - noise - noise_count { return "" }
        default { error "qb_blk_hook: unknown stage $stage" }
    }
}
source [file normalize $::env(QC_FLOW)/../../qc18bacc/flow/signoff/pt/blk.tcl]
