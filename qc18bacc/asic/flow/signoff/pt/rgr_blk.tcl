# PrimeTime sign-off of the routed regression block qb_lane_n at one corner (blocks/rgr/run.sh post / eco): the generic
# block sign-off signoff/pt/blk.tcl with the IO budget blocks/rgr/io_budget.tcl.  Classes beyond blk.tcl's: input ->
# reg, reg -> output, hold reg -> output.  No feedthrough.
# Chain IO as ICC2 (R109, blocks/rgr/icc2.cfg P(IO_LOAD) / P(IO_DRV): the lanes abut like the columns, y_o[b] -> the next
# lane's x[b]): y_o[b] load = own x[b] net capacitance, x[b] driven by the chain drive model (R138, blocks/col/io_budget.tcl
# qb5_io_drv_fix, as the column's act: the own y_o[b] driver cell with its own input slew, port load -max = own y_o[b] wire,
# bounds {1 1 1}, drive delay cancelled per bit / edge / min-max).  [M] rg8d73b84a, ICC2 alone with the chain IO: PrimeTime
# with the SDC's 4 x INVD4 on y_o saw 24 max_transition violators in 4 corners, none in its references.  The timing state
# is the noise state (blk.tcl's default: every input port has a driving cell; R138 removed the x noise state, which put
# the SDC's input driving cell back on x for the noise analysis only).
set ::QB_BLK_IO_BUDGET [file normalize $::env(QC_FLOW)/../../qc18bacc/asic/flow/blocks/rgr/io_budget.tcl]
proc qb_blk_hook {stage args} {
    set in [remove_from_collection [all_inputs] [get_ports clk]]
    switch $stage {
        setup {
            qb5_io_load y_o [qb5_io_caps x {apply {p {get_attribute [get_nets -of_objects $p] total_capacitance_max}}}]
            update_timing
            set ::QB5_DRV_RES [qb5_io_drv_fix x y_o {}]
        }
        head  { puts [lindex $args 0] [format "x_drive own y_o driver per bit, input slew = own, port load max = own y_o wire, fixed-point residual %.5f ns, cancellation residual %.6f ns; y_o load own x net" {*}$::QB5_DRV_RES] }
        max   { return [list in2reg [list -from $in -to [lindex $args 0]] reg2out [list -to [all_outputs]]] }
        hold  { return [list hold_reg2out [list -to [all_outputs]]] }
        tcq - lines - paths - noise - noise_count { return "" }
        default { error "qb_blk_hook: unknown stage $stage" }
    }
}
source [file normalize $::env(QC_FLOW)/../../qc18bacc/asic/flow/signoff/pt/blk.tcl]
