#!/usr/bin/env bash
# Bit-exact self-check of qf_maps against gen_maps.py (tb_qf_maps.sv; shared part qf_bench.sh).
#   RTL mode:     fp16acc/hw/tb/run_tb_maps.sh [N] [seed]
#     N random-traffic cycles (default 20000) besides the directed sections.  Verilator 5.050 --binary build of
#     ../rtl/qf_maps.f (or QF_RTL/qf_maps.f: a directory with the same files) + tb_qf_maps.f; the bench's +cfg line
#     gives FETCH_LAT / WR_LAT to gen_maps.py, then the bench runs the vectors.  Build / vectors in QF_TB_WORK (kept)
#     or else in a fresh mktemp directory under fp16acc/hw/tb, removed on exit; QF_TB_VEC=<dir> writes the vectors
#     there instead (kept: a pre-made vector directory for netlist mode, checked on the RTL as it is made).
#   Netlist mode: QB_FPGA_BENCH and QB_FPGA_OUT set (qc18bacc/fpga/run.sh blocksim, fp16acc/fpga/qf_maps.design):
#     fp16acc/hw/tb/run_tb_maps.sh <vector dir>...   pre-made directories (nothing generated on the server): for
#     each, "$QB_FPGA_BENCH" +cfg must print the line of its cfg.txt, then "$QB_FPGA_BENCH" +vec=<dir>.
#     Pre-make (default N 20000: ~16 MB, 21382 cycles, checks 810695):
#       QF_TB_VEC=<dir> fp16acc/hw/tb/run_tb_maps.sh
# A vector directory whose cfg.txt differs from the bench's +cfg line is refused in both modes.  Prints
# gen_maps.py's coverage line (RTL mode) and the bench's "QF_MAPS_TB ... PASS|FAIL" line per run; exit status
# non-zero on any failure.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/qf_bench.sh"
if [ -n "${QB_FPGA_BENCH:-}" ]; then
    qf_netlist QF_MAPS "$@"
    exit
fi
RTL=${QF_RTL:-$HERE/../rtl}
n=${1:-20000} seed=${2:-1}
qf_work
qf_build tb_qf_maps "$QF_D" "$RTL/qf_maps.f" "$HERE/tb_qf_maps.f"
cfg=$(qf_cfg QF_MAPS "$QF_D/obj/sim")
[[ $cfg =~ ^QF_MAPS_CFG\ fetch\ ([0-9]+)\ wr\ ([0-9]+)$ ]] || { echo "QF_MAPS_TB bad configuration line '$cfg'"; exit 1; }
v=${QF_TB_VEC:-$QF_D/vec}
python3 -I "$HERE/gen_maps.py" --fetch "${BASH_REMATCH[1]}" --wrlat "${BASH_REMATCH[2]}" --n "$n" --seed "$seed" --out "$v"
qf_vec_run QF_MAPS "$v" "$QF_D/sim.log" "$QF_D/obj/sim"
