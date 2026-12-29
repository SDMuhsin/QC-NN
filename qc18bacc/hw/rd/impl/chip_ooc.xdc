## Out-of-context full chip rd_chip (rtl/rd_chip.sv): clock period ::RD_PERIOD ns, default 7.000 (set by flow.tcl from launch.sh -p; read unmanaged,
## so Tcl is allowed).  I/O budget as gate/ooc_7ns.xdc: half a period datapath-only on the stream ports (3.5 ns at 7 ns).
## rst_n is asynchronous to clk and enters through rd_rst's 2-register synchroniser (ASYNC_REG): no timing path.
if {![info exists ::RD_PERIOD]} { set ::RD_PERIOD 7.000 }
create_clock -name clk -period $::RD_PERIOD [get_ports clk]
set_property HD.CLK_SRC BUFGCE_X0Y0 [get_ports clk]
set_false_path -from [get_ports rst_n]
set_max_delay -datapath_only [expr {$::RD_PERIOD / 2.0}] -from [get_ports {pg_vld pg_data[*] px_vld px_data[*] lo_rdy}]
set_max_delay -datapath_only [expr {$::RD_PERIOD / 2.0}] -from [get_clocks clk] -to [get_ports {pg_rdy px_rdy lo_vld lo_data[*] run err}]
