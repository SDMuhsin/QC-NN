#!/usr/bin/env bash
# Bit-exact self-check of qf_lane against gen_lane.py (tb_qf_lane.sv; shared part qf_bench.sh).
#   RTL mode:     fp16acc/hw/tb/run_tb_lane.sh CKPT [N] [seed]
#     CKPT: the checkpoint of the golden trace (read only); N random lanes (default 300000).  Verilator 5.050 --binary
#     build of ../rtl/qf_lane.f (or QF_RTL/qf_lane.f: a directory with the same files) + tb_qf_lane.f; the bench's
#     +cfg line gives the latency to gen_lane.py, then the bench runs the vectors.  Build / vectors in QF_TB_WORK
#     (kept) or else in a fresh mktemp directory under fp16acc/hw/tb, removed on exit; QF_TB_VEC=<dir> writes the
#     vectors there instead (kept: a pre-made vector directory for netlist mode, checked on the RTL as it is made).
#   Netlist mode: QB_FPGA_BENCH and QB_FPGA_OUT set (qc18bacc/fpga/run.sh blocksim, fp16acc/fpga/qf_lane.design):
#     fp16acc/hw/tb/run_tb_lane.sh <vector dir>...   pre-made directories (no torch / numpy / checkpoint needed):
#     for each, "$QB_FPGA_BENCH" +cfg must print the line of its cfg.txt, then "$QB_FPGA_BENCH" +vec=<dir>.
#     Pre-make (default N 300000: ~25 MB, checks 1361485):
#       QF_TB_VEC=<dir> fp16acc/hw/tb/run_tb_lane.sh CKPT
# A vector directory whose cfg.txt differs from the bench's +cfg line is refused in both modes.  Prints
# gen_lane.py's class / coverage line (RTL mode) and the bench's "QF_LANE_TB ... PASS|FAIL" line per run; exit status
# non-zero on any failure.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/qf_bench.sh"
if [ -n "${QB_FPGA_BENCH:-}" ]; then
    qf_netlist QF_LANE "$@"
    exit
fi
RTL=${QF_RTL:-$HERE/../rtl}
[ $# -ge 1 ] || { echo "usage: $0 CKPT [N] [seed]"; exit 2; }
ckpt=$1 n=${2:-300000} seed=${3:-1}
qf_work
qf_build tb_qf_lane "$QF_D" "$RTL/qf_lane.f" "$HERE/tb_qf_lane.f"
cfg=$(qf_cfg QF_LANE "$QF_D/obj/sim")
[[ $cfg =~ ^QF_LANE_CFG\ lat\ ([0-9]+)$ ]] || { echo "QF_LANE_TB bad configuration line '$cfg'"; exit 1; }
v=${QF_TB_VEC:-$QF_D/vec}
python3 -I "$HERE/gen_lane.py" --lat "${BASH_REMATCH[1]}" --ckpt "$ckpt" --n "$n" --seed "$seed" --out "$v"
qf_vec_run QF_LANE "$v" "$QF_D/sim.log" "$QF_D/obj/sim"
