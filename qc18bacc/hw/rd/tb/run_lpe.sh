#!/usr/bin/env bash
# Verilator bench of lpe_chain (tb_lpe.sv) on the vectors of export_lpe.py:
#   qc18bacc/hw/rd/tb/run_lpe.sh <vector dir> <npe>      builds the simulator for NPE = <npe> (once) and runs it; exit status 0 = PASS
#   qc18bacc/hw/rd/tb/run_lpe.sh --wrap <scratch dir>     wrap test: synthetic vectors whose raw sums leave the ACC_W = 11 range (export_lpe_wrap.py), 7 PEs
# Environment: QB_TB_WORK (build dir root, default /tmp/$USER/qc18bacc/rd), VERILATOR, LPE_PLUSARGS (e.g. +gap=3).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); RTL=$HERE/../rtl
. "$HERE/win_src.sh"
if [ "${1:-}" = "--wrap" ]; then
    python3 "$HERE/export_lpe_wrap.py" "$2/wrap7" --npe 7
    exec "$0" "$2/wrap7" 7
fi
VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}
DIR=$1; NPE=$2
WORK=${QB_TB_WORK:-/tmp/${USER:-$(id -un)}/qc18bacc/rd}/lpe_npe$NPE
mkdir -p "$WORK"
if [ ! -x "$WORK/obj/sim" ] || [ -n "$(find "$RTL" "$HERE/tb_lpe.sv" "$HERE/tb_win_drv.sv" -newer "$WORK/obj/sim" -print -quit)" ]; then
    "$VL" --binary --timing -j 8 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNOPTFLAT --Mdir "$WORK/obj" -o sim -GNPE="$NPE" \
        --top-module tb_lpe "$RTL/lpe_seq.sv" "$RTL/lpe_mem.sv" "$RTL/lpe_sel.sv" "$RTL/lpe_acc.sv" "$RTL/lpe.sv" "$RTL/lpe_chain.sv" $(win_src "$RTL" "$HERE") \
        "$HERE/tb_lpe.sv" > "$WORK/build.log" 2>&1 || { tail -40 "$WORK/build.log"; exit 1; }
fi
"$WORK/obj/sim" +dir="$DIR" ${LPE_PLUSARGS:-} | tee "$DIR/sim.log" | grep -E 'LPE_TB|COUNT|MISMATCH|EXTRA|Error|error|Fatal'
grep -q 'LPE_TB .* PASS' "$DIR/sim.log"
