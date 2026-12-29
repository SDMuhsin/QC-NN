## Out-of-context full chip rd_chip (rtl/rd_chip.sv): 7.000 ns clock; I/O budget as gate/ooc_7ns.xdc: 3.5 ns datapath-only on the stream ports.
## rst_n is asynchronous to clk and enters through rd_rst's 2-register synchroniser (ASYNC_REG): no timing path.
create_clock -name clk -period 7.000 [get_ports clk]
set_property HD.CLK_SRC BUFGCE_X0Y0 [get_ports clk]
set_false_path -from [get_ports rst_n]
set_max_delay -datapath_only 3.5 -from [get_ports {pg_vld pg_data[*] px_vld px_data[*] lo_rdy}]
set_max_delay -datapath_only 3.5 -from [get_clocks clk] -to [get_ports {pg_rdy px_rdy lo_vld lo_data[*] run err}]
