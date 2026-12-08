"""fp16acc.compile: the compile side of the binary16-activation accelerator (see README.md).

Modules: layout (host-port and memory bit formats), program (golden -> descriptors + host writes), schedule (descriptors
-> command stream), machine (host writes + schedule -> map writes + logits), verify (machine vs golden), textio (bench
files), stats (workload), export (bench vectors command), faults (seeded-fault hooks), selftest (tests).
"""
