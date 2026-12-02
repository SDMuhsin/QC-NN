# qc18bacc FPGA track

FPGA implementation of the qc18bacc 1-bit-activation QC ResNet-18 accelerator, the sibling of the ASIC track in
`../asic/` (TSMC 65 nm flow `asic/flow/`, memory-macro mapping `asic/tech/`).  Both tracks share the RTL and benches in
`../hw/` (`hw/rtl/`, `hw/tb/`): this track imports `hw/rtl` through file lists relative to this directory and never
copies or forks it; FPGA-specific files (memory mapping, constraints, build scripts) live here only.
