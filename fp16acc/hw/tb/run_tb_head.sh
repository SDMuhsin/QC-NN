#!/usr/bin/env bash
# Bit-exact self-check of qf_head against gen_head.py (tb_qf_head.sv; shared part qf_bench.sh).
#   RTL mode:     fp16acc/hw/tb/run_tb_head.sh CKPT [images] [seed]
#     CKPT = the network checkpoint (read only), images >= 3 (CPU only).  Verilator 5.050 --binary build of
#     ../rtl/qf_head.f (or QF_RTL/qf_head.f: a directory with the same files) + tb_qf_head.f; gen_head.py writes the
#     commands, then the bench runs them.  Build / vectors in QF_TB_WORK (kept) or else in a fresh mktemp directory
#     under fp16acc/hw/tb, removed on exit; QF_TB_VEC=<dir> writes the vectors there instead (kept: a pre-made
#     vector directory for netlist mode, checked on the RTL as it is made).
#   Netlist mode: QB_FPGA_BENCH and QB_FPGA_OUT set (qc18bacc/fpga/run.sh blocksim, fp16acc/fpga/qf_head.design):
#     fp16acc/hw/tb/run_tb_head.sh <vector dir>...   pre-made directories (no torch / checkpoint needed): for each,
#     "$QB_FPGA_BENCH" +cfg must print the line of its cfg.txt, then "$QB_FPGA_BENCH" +vec=<dir>.
#     Pre-make (default: 3 images + 11 synthetic cases, 19 runs: ~3 MB):
#       QF_TB_VEC=<dir> fp16acc/hw/tb/run_tb_head.sh CKPT
# A vector directory whose cfg.txt differs from the bench's +cfg line is refused in both modes.  Prints
# gen_head.py's case line (RTL mode) and the bench's "QF_HEAD_TB ..." lines per run; exit status non-zero on any
# failure.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/qf_bench.sh"
if [ -n "${QB_FPGA_BENCH:-}" ]; then
    qf_netlist QF_HEAD "$@"
    exit
fi
RTL=${QF_RTL:-$HERE/../rtl}
[ $# -ge 1 ] || { echo "usage: $0 CKPT [images] [seed]"; exit 2; }
ckpt=$1 images=${2:-3} seed=${3:-1}
qf_work
qf_build tb_qf_head "$QF_D" "$RTL/qf_head.f" "$HERE/tb_qf_head.f"
qf_cfg QF_HEAD "$QF_D/obj/sim" > /dev/null
v=${QF_TB_VEC:-$QF_D/vec}
CUDA_VISIBLE_DEVICES= python3 -I "$HERE/gen_head.py" "$ckpt" --images "$images" --seed "$seed" --out "$v"
qf_vec_run QF_HEAD "$v" "$QF_D/sim.log" "$QF_D/obj/sim"
