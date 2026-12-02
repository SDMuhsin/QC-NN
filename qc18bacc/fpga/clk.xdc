# Timing constraints of qb_chip, read unmanaged (Tcl): the one clock, period from run.sh (QB_FPGA_PERIOD, ns).  Out of
# context: the clock is modelled as driven by a global buffer (HD.CLK_SRC) so placement / routing / timing see a clock
# tree.  Ports, the standard out-of-context way: no external clock edge is modelled; every path from an input port
# (except clk) and every path from a clk register to an output port gets set_max_delay -datapath_only QB_FPGA_IO x
# period (default 0.5), a setup budget of the in-block port path only.  -datapath_only drops the clock skew and the
# hold check of these paths: port interface timing (input / output delays, hold) belongs to the integrating system.
# check_timing then reports these input ports as partial_input_delay (max only, no min: no hold check, by
# design); no_input_delay, no_output_delay, partial_output_delay and unconstrained_internal_endpoints are 0.
set qb_p $::env(QB_FPGA_PERIOD)
set qb_io [expr {$qb_p * $::env(QB_FPGA_IO)}]
create_clock -name clk -period $qb_p [get_ports clk]
set_property HD.CLK_SRC BUFGCE_X0Y0 [get_ports clk]
set_max_delay -datapath_only $qb_io -from [get_ports -filter {DIRECTION == IN && NAME != clk}]
set_max_delay -datapath_only $qb_io -from [get_clocks clk] -to [all_outputs]   ;# -datapath_only needs a -from
