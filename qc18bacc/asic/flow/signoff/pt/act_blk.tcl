# PrimeTime sign-off of the routed act-supply block qb_act2_blk at one corner (blocks/act/run.sh post / eco): the generic
# block sign-off signoff/pt/blk.tcl with the IO budget blocks/act/io_budget.tcl (the column's budget procs on the act
# classes; act[*] the source end of the act chain, common/act_chain.tcl).  Classes beyond blk.tcl's: read data -> reg,
# controls -> reg, reg -> act, reg -> the other outputs, hold reg -> act.  The act[b] port buffers (QB5_FT, synth/
# act_dc_hook.tcl) dont_touch with their nets; the inputs keep the SDC's driving cells, so the timing state is the noise
# state (blk.tcl's default).
# act[b] drives column 0's act[b]: its load is column 0's own act[b] net of this corner, per bit, from the column run's
# act-input record (blocks/act/io_budget.tcl qb7_col_in: one producer, freshness-checked; as ICC2, blocks/act/icc2.cfg
# P(IO_LOAD)), and the session holds act[b] to column 0's assumptions (common/act_chain.tcl qb_act_in_judge; verdict
# opt-in gate act_contract) against the column's act drive model (R138, blocks/col/io_budget.tcl qb5_io_drv_*), measured
# here by the same procedure (qb5_io_drv act: the one leaf driver of each act[b] net, error otherwise): act_driver =
# act[b]'s driver not the model's cell / pin QB5_FT (BUFFD4/Z: the column's timing and noise model of act[b]), act_slew =
# any of that driver's input slews (rise / fall x max / min) outside the record's bounds of its edge, [LO x S, HI x S],
# act_wire = the act[b] net's wire capacitance above the record's CF x W (R135: act[b] port transitions in a window).
set ::QB_BLK_IO_BUDGET [file normalize $::env(QC_FLOW)/../../qc18bacc/asic/flow/blocks/act/io_budget.tcl]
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
            lassign [qb_act_in_judge $::QB7_REC [qb5_io_drv act]] nd ns nw w
            puts [lindex $args 0] "act_contract $w"
            puts "QB_PT_SIGNOFF act_driver $nd act_slew $ns act_wire $nw"
        }
        tcq - paths - noise - noise_count { return "" }
        default { error "qb_blk_hook: unknown stage $stage" }
    }
}
source [file normalize $::env(QC_FLOW)/../../qc18bacc/asic/flow/signoff/pt/blk.tcl]
