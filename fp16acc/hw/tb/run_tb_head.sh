#!/usr/bin/env bash
# Bit-exact self-check of qf_head against gen_head.py (Verilator 5.050 --binary; CPU only):
#   fp16acc/hw/tb/run_tb_head.sh CKPT [images] [seed]   CKPT = the network checkpoint (read only), images >= 3
# RTL from fp16acc/hw/rtl (file list qf_head.f), or from QF_RTL (a directory with the same files).
# Build / vectors in QF_TB_WORK (kept) or else in a fresh mktemp directory under fp16acc/hw/tb, removed on exit.
# Prints gen_head.py's case line and the bench's "QF_HEAD_TB ... PASS|FAIL" line; exit status non-zero on FAIL.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
RTL=${QF_RTL:-$HERE/../rtl}
VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}
[ $# -ge 1 ] || { echo "usage: $0 CKPT [images] [seed]"; exit 2; }
ckpt=$1 images=${2:-3} seed=${3:-1}
if [ -n "${QF_TB_WORK:-}" ]; then
    d=$QF_TB_WORK; mkdir -p "$d"
else
    d=$(mktemp -d "$HERE/work.XXXXXX"); trap 'rm -rf "$d"' EXIT
fi
srcs=()
while read -r f; do [ -n "$f" ] && srcs+=("$RTL/$f"); done < "$RTL/qf_head.f"
"$VL" --binary -j 8 -Wno-fatal --Mdir "$d/obj" -o sim --top-module tb_qf_head \
    "${srcs[@]}" "$HERE/tb_qf_head.sv" > "$d/build.log" 2>&1 || { tail -20 "$d/build.log"; exit 1; }
CUDA_VISIBLE_DEVICES= python3 -I "$HERE/gen_head.py" "$ckpt" --images "$images" --seed "$seed" --out "$d/vec"
set +e
"$d/obj/sim" +cmd="$d/vec/cmd.txt" > "$d/sim.log" 2>&1; rc=$?
set -e
grep -m 20 -E 'QF_HEAD_TB|MISMATCH|Error|error' "$d/sim.log"
exit $rc
