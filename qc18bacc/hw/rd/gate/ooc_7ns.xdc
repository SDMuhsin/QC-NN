## Out-of-context route-gate top (gate/mktop.py): 7.000 ns clock; din / rstn_in / dout are registered harness ports
create_clock -name clk -period 7.000 [get_ports clk]
set_property HD.CLK_SRC BUFGCE_X0Y0 [get_ports clk]
set_max_delay -datapath_only 3.5 -from [get_ports {din rstn_in}]
set_max_delay -datapath_only 3.5 -from [get_clocks clk] -to [get_ports dout]
