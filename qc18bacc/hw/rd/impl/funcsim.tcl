# Functional (zero-delay) Verilog netlist of a routed checkpoint, for the netlist simulation that produces the SAIF (impl/saif.sh):
#   vivado -mode batch -source funcsim.tcl -tclargs <routed dcp> <out .v>
# Prints RD_FUNCSIM <out> cells <n> nets <n>.
lassign $argv dcp out
open_checkpoint $dcp
write_verilog -mode funcsim -force $out
puts "RD_FUNCSIM $out cells [llength [get_cells -hier]] nets [llength [get_nets -hier]]"
