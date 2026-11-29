# IO budget of the regression block qb_lane_n: the column's budget procs (blocks/col/io_budget.tcl: input -max budget,
# -min = early clock arrival + fastest library clock -> Q, output -max / -min) with this block's port classes as
# fractions of the period (the column's north inputs / south outputs; rst_n the sign-off limit QB_RST_IN, R132, as every
# block budget).  No act / act_o: no feedthrough, no act driving cell.
source [file join [file dirname [file normalize [info script]]] .. .. common limits.tcl]
set ::QB5_BUDGET [list \
    in  {x[*] m[*] sh[*] h[*] r[*] t[*] vld mode} 0.30 \
    in  {rst_n}                                   [qb_limit QB_RST_IN] \
    out {y_o[*] b_o vld_o}                        0.25]
source [file join [file dirname [file normalize [info script]]] .. col io_budget.tcl]
