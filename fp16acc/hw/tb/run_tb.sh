#!/usr/bin/env bash
# Bit-exact self-check of qf_fx + a chain of qf_pe against gen.py (Verilator 5.050 --binary):
#   fp16acc/hw/tb/run_tb.sh [N] [seed] [NPE]       N random cycles after the directed sections (default 20000)
# RTL from fp16acc/hw/rtl (file list qf_pe.f + qf_fx.sv), or from QF_RTL (a directory with the same files).
# Build / vectors in QF_TB_WORK (kept) or else in a fresh mktemp directory under fp16acc/hw/tb, removed on exit.
# Prints gen.py's coverage line and the bench's "QF_PE_TB ... PASS|FAIL" line; exit status non-zero on FAIL.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
RTL=${QF_RTL:-$HERE/../rtl}
VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}
n=${1:-20000} seed=${2:-1} npe=${3:-2} kb=9
if [ -n "${QF_TB_WORK:-}" ]; then
    d=$QF_TB_WORK; mkdir -p "$d"
else
    d=$(mktemp -d "$HERE/work.XXXXXX"); trap 'rm -rf "$d"' EXIT
fi
srcs=()
while read -r f; do [ -n "$f" ] && srcs+=("$RTL/$f"); done < "$RTL/qf_pe.f"
"$VL" --binary -j 8 -Wno-fatal --Mdir "$d/obj" -o sim -GKB="$kb" -GNPE="$npe" --top-module tb_qf_pe \
    "${srcs[@]}" "$RTL/qf_fx.sv" "$HERE/tb_qf_pe.sv" > "$d/build.log" 2>&1 || { tail -20 "$d/build.log"; exit 1; }
lat=$("$d/obj/sim" +lat | sed -n 's/^QF_PE_LAT \([0-9]*\)$/\1/p')
[ -n "$lat" ] || { echo "QF_PE_TB no latency from the bench"; exit 1; }
python3 -I "$HERE/gen.py" --lat "$lat" --kb "$kb" --npe "$npe" --n "$n" --seed "$seed" --out "$d/vec"
set +e
"$d/obj/sim" +stim="$d/vec/stim.txt" +exp="$d/vec/exp.txt" > "$d/sim.log" 2>&1; rc=$?
set -e
grep -m 20 -E 'QF_PE_TB|MISMATCH|Error|error' "$d/sim.log"
exit $rc
