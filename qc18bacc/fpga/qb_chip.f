// qb_chip FPGA build (top qb_chip): the ASIC chip configuration, i.e. the RTL and defines of asic/tech/qb_chip_tech_r5e.f
// plus the chip defines of asic/flow/synth/run.sh chip (R10W + QB_TOP_PTR=1; run.sh appends them from that script), with
// the ARM-macro mapping qb_mem_tech.sv replaced by mem/qb_mem_fpga.sv (same modules / ports).  qb_core is the RTL
// u_core of qb_top (the ASIC chip links 8 column hard blocks there instead, port-timing-equivalent).
// Syntax (run.sh): +define+A[=v]+..., -f <file list>, -x <basename> (drop that source), <source>; paths relative to
// the file that names them.
-f ../asic/tech/qb_chip_tech_r5e.f
-x qb_mem_tech.sv
mem/qb_mem_fpga.sv
