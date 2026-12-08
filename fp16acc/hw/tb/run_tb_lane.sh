#!/usr/bin/env bash
# Bit-exact self-check of qf_lane against gen_lane.py (Verilator 5.050 --binary):
#   fp16acc/hw/tb/run_tb_lane.sh CKPT [N] [seed]     CKPT: the checkpoint of the golden trace (read only);
#                                                     N random lanes (default 300000)
# RTL from fp16acc/hw/rtl (file list qf_lane.f), or from QF_RTL (a directory with the same files).
# Build / vectors in QF_TB_WORK (kept) or else in a fresh mktemp directory under fp16acc/hw/tb, removed on exit.
# Prints gen_lane.py's class / coverage line and the bench's "QF_LANE_TB ... PASS|FAIL" line; exit status non-zero
# on FAIL.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
RTL=${QF_RTL:-$HERE/../rtl}
VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}
[ $# -ge 1 ] || { echo "usage: $0 CKPT [N] [seed]"; exit 2; }
ckpt=$1 n=${2:-300000} seed=${3:-1}
if [ -n "${QF_TB_WORK:-}" ]; then
    d=$QF_TB_WORK; mkdir -p "$d"
else
    d=$(mktemp -d "$HERE/work.XXXXXX"); trap 'rm -rf "$d"' EXIT
fi
srcs=()
while read -r f; do [ -n "$f" ] && srcs+=("$RTL/$f"); done < "$RTL/qf_lane.f"
"$VL" --binary -j 8 -Wno-fatal --Mdir "$d/obj" -o sim --top-module tb_qf_lane \
    "${srcs[@]}" "$HERE/tb_qf_lane.sv" > "$d/build.log" 2>&1 || { tail -20 "$d/build.log"; exit 1; }
lat=$("$d/obj/sim" +lat | sed -n 's/^QF_LANE_LAT \([0-9]*\)$/\1/p')
[ -n "$lat" ] || { echo "QF_LANE_TB no latency from the bench"; exit 1; }
python3 -I "$HERE/gen_lane.py" --lat "$lat" --ckpt "$ckpt" --n "$n" --seed "$seed" --out "$d/vec"
set +e
"$d/obj/sim" +stim="$d/vec/stim.txt" +exp="$d/vec/exp.txt" > "$d/sim.log" 2>&1; rc=$?
set -e
grep -m 20 -E 'QF_LANE_TB|MISMATCH|Error|error' "$d/sim.log"
exit $rc
