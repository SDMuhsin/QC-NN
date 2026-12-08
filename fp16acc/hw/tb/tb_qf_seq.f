// The qf_seq bench without the sequencer (syntax: qc18bacc/fpga/qb_chip.f): the latency package, the bench.
// run_tb_seq.sh compiles it after ../rtl/qf_seq.f (RTL); qc18bacc/fpga/run.sh blocksim with the routed netlist of
// qf_seq (qf_seq.design).
../rtl/qf_mem_pkg.sv
tb_qf_seq.sv
