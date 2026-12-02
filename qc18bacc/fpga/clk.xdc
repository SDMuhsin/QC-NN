# Timing constraints of qb_chip, read unmanaged (Tcl): the one clock, period from run.sh (QB_FPGA_PERIOD, ns).  Out of
# context: the clock is modelled as driven by a global buffer (HD.CLK_SRC) so placement / routing / timing see a clock
# tree; every other port is a virtual synchronous port of clk with QB_FPGA_IO (fraction of the period, default 0.3)
# of the period outside the block on each side (input delay, output delay), so no port is unconstrained.
set qb_p $::env(QB_FPGA_PERIOD)
set qb_io [expr {$qb_p * $::env(QB_FPGA_IO)}]
create_clock -name clk -period $qb_p [get_ports clk]
set_property HD.CLK_SRC BUFGCE_X0Y0 [get_ports clk]
set_input_delay -clock clk $qb_io [get_ports -filter {DIRECTION == IN && NAME != clk}]
set_output_delay -clock clk $qb_io [all_outputs]
