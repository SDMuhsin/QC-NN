"""fp16acc: bit-exact golden model of the binary16-activation QC ResNet-18 FPGA accelerator.

Modules: arith (fx, lane rounding, head), conv (ternary GEMM accumulator), net (checkpoint
-> golden network, forward + trace), evaluate / testset (top-1 commands), oracle + selftest* (test-only references
and the test suite); compile/ (program image, schedule, executable machine, chip bench vectors).
"""
