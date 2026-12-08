#!/usr/bin/env bash
# Bit-exact self-check of qf_core against the golden:
#   RTL (default):   fp16acc/hw/tb/run_tb_core.sh CKPT [N] [seed]
#     Verilator 5.050 --binary build of ../rtl/qf_core.f + tb_qf_core.f, then source A (gen_core.py: N random cycles
#     after the directed sections, default 6000) and source B (gen_core_net.py: segments of the command stream of one
#     VALIDATION image (index 60) on the executable machine of CKPT; torch, CPU), each one bench run.
#   Netlist (QB_FPGA_BENCH set: qc18bacc/fpga/run.sh blocksim, fp16acc/fpga/README.md): fp16acc/hw/tb/run_tb_core.sh
#     [N] [seed] [VECDIR ...]; no build, no torch: source A made here, then every VECDIR (pre-made vectors, e.g. the
#     vec_b of an RTL run with QF_TB_WORK set), each one run of "$QB_FPGA_BENCH" <plusarg>... (the bench compiled with the
#     routed netlist; it refuses vectors made for another latency).
# Both modes ask the compiled bench for its latencies (+cfg: QF_CORE_CFG line) and give those to the generators.  Work
# dir QB_FPGA_OUT (netlist mode) or QF_TB_WORK (kept; its vec_a / vec_b are vector directories), else a fresh mktemp
# directory under fp16acc/hw/tb, removed on exit.  The RTL build first checks that ../rtl/qf_core.f reaches every source
# of qf_col.f and qf_lane.f exactly once.  Prints the generators' lines and every bench run's "QF_CORE_TB ... PASS|FAIL"
# line; exit status non-zero unless every run passes.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}
. "$HERE/flist.sh"

# cfg <bench command>...: the generator arguments of the compiled bench's latencies
cfg() {
    local c
    c=$("$@" +cfg 2>&1) || { echo "QF_CORE_TB the bench +cfg exit status non-zero" >&2; return 1; }
    c=$(sed -n 's/^QF_CORE_CFG lat \([0-9]*\) col_lat \([0-9]*\) lane_lat \([0-9]*\)$/--lat \1 --col-lat \2 --lane-lat \3/p' <<< "$c")
    [ -n "$c" ] || { echo "QF_CORE_TB no QF_CORE_CFG line from the bench" >&2; return 1; }
    echo "$c"
}

# run <vector dir> <log> <bench command>...: the bench on the vectors of <vector dir>; its exit status
run() {
    local v=$1 l=$2 rc=0; shift 2
    [ -s "$v/stim.txt" ] && [ -s "$v/exp.txt" ] || { echo "QF_CORE_TB $v: no stim.txt / exp.txt"; return 1; }
    "$@" +stim="$v/stim.txt" +exp="$v/exp.txt" > "$l" 2>&1 || rc=$?
    grep -m 20 -E 'QF_CORE_TB|MISMATCH|Error|error' "$l" || true
    return $rc
}

bad=0
if [ -n "${QB_FPGA_BENCH:-}" ]; then
    n=${1:-6000} seed=${2:-1}
    d=${QB_FPGA_OUT:?QB_FPGA_OUT}; mkdir -p "$d"
    c=$(cfg "$QB_FPGA_BENCH")
    python3 -I "$HERE/gen_core.py" $c --n "$n" --seed "$seed" --out "$d/vec_a"
    run "$d/vec_a" "$d/sim_a.log" "$QB_FPGA_BENCH" || bad=$((bad + 1))
    i=0
    for v in "${@:3}"; do
        run "$v" "$d/sim_v$i.log" "$QB_FPGA_BENCH" || bad=$((bad + 1))
        i=$((i + 1))
    done
    [ $bad = 0 ]
    exit
fi

[ $# -ge 1 ] && [ $# -le 3 ] && [ -f "$1" ] || { echo "QF_CORE_TB usage: run_tb_core.sh CKPT [N] [seed] (CKPT a file)"; exit 1; }
ckpt=$1 n=${2:-6000} seed=${3:-1}
core=$(flist "$HERE/../rtl/qf_core.f")
want=$(flist "$HERE/../rtl/qf_col.f" && flist "$HERE/../rtl/qf_lane.f" && realpath -e "$HERE/../rtl/qf_core.sv")
[ -z "$(sort <<< "$core" | uniq -d)" ] && [ "$(sort <<< "$core")" = "$(sort -u <<< "$want")" ] ||
    { echo "QF_CORE_TB ../rtl/qf_core.f does not reach the sources of qf_col.f + qf_lane.f + qf_core.sv once each"; exit 1; }
if [ -n "${QF_TB_WORK:-}" ]; then
    d=$QF_TB_WORK; mkdir -p "$d"
else
    d=$(mktemp -d "$HERE/work.XXXXXX"); trap 'rm -rf "$d"' EXIT
fi
l=$(echo "$core" && flist "$HERE/tb_qf_core.f")
mapfile -t srcs < <(awk '!s[$0]++' <<< "$l")
"$VL" --binary -j 8 -Wno-fatal -Werror-USERFATAL --Mdir "$d/obj" -o sim --top-module tb_qf_core "${srcs[@]}" > "$d/build.log" 2>&1 ||
    { tail -n 20 "$d/build.log"; exit 1; }
c=$(cfg "$d/obj/sim")
python3 -I "$HERE/gen_core.py" $c --n "$n" --seed "$seed" --out "$d/vec_a"
run "$d/vec_a" "$d/sim_a.log" "$d/obj/sim" || bad=$((bad + 1))
python3 -I "$HERE/gen_core_net.py" --ckpt "$ckpt" $c --out "$d/vec_b"
run "$d/vec_b" "$d/sim_b.log" "$d/obj/sim" || bad=$((bad + 1))
[ $bad = 0 ]
