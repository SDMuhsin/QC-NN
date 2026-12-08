// qf_chip: every source of the chip exactly once.  The block lists overlap and neither file-list reader (the flow's
// flist in qc18bacc/fpga/run.sh, hw/tb/flist.sh) drops a repeated source, so two lists cover the shared sources and
// the other blocks are named as plain sources:
//   qf_core.f  qf_pkg, the PE, the block-code decoder, qf_col, qf_fx and the lane, qf_core
//   qf_maps.f  qf_mem_pkg, qf_ram, qf_maps
//   qf_head.sv, qf_seq.sv (the rest of qf_head.f / qf_seq.f is reached above), then the top
-f qf_core.f
-f qf_maps.f
qf_head.sv
qf_seq.sv
qf_top.sv
qf_chip.sv
