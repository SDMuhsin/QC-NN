// The qf_pe bench without the PE (syntax: qc18bacc/fpga/qb_chip.f): package, qf_fx harness, bench.  run_tb.sh compiles
// it after ../rtl/qf_pe.f (RTL); qc18bacc/fpga/run.sh blocksim with the routed netlist of qf_pe (qf_pe.design).
../rtl/qf_pkg.sv
../rtl/qf_fx.sv
tb_qf_pe.sv
