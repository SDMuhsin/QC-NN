// qf_core: the column (its own list: qf_pkg, the PE, the block-code decoder, qf_col), then the lane's sources that the
// column list does not reach (qf_lane.f without its qf_pkg.sv), then the core.  Neither file-list reader (the flow's
// flist in qc18bacc/fpga/run.sh, hw/tb/flist.sh) drops a repeated source, so `-f qf_lane.f` here would compile qf_pkg.sv
// twice in synthesis; run_tb_core.sh checks that this list reaches exactly the sources of qf_col.f + qf_lane.f, once.
-f qf_col.f
qf_fx.sv
qf_lane_mul.sv
qf_lane_rne.sv
qf_lane.sv
qf_core.sv
