#!/usr/bin/env bash
# Bit-exact bench of rq_lane against the p2 golden on every lane-export row of one seed (stem, binary sc / c2 incl. identity
# shortcuts, b6.hm), Verilator --binary:
#   qc18bacc/hw/rd/tb/run_rq.sh <best.pt | params.txt> <tag> [seed]      exit status 0 = PASS
# A checkpoint is first exported with qc18bacc/hw/tb/export_f.py (GPU 0); vectors come from qc18bacc/hw/tb/gen_f.py (real).
# Environment: QB_TB_WORK (build dir root, default /tmp/$USER/qc18bacc/rd), VERILATOR, RQ_DEFS (extra defines, e.g. -DRQ_MUT_RND
# for a seeded fault: the bench must then FAIL).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); RTL=$HERE/../rtl; GTB=$HERE/../../tb
VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}
SRC=$1 TAG=$2 SEED=${3:-1}
D=${QB_TB_WORK:-/tmp/${USER:-$(id -un)}/qc18bacc/rd}/rq_$TAG; mkdir -p "$D"
case "$SRC" in
    *.pt) CUDA_VISIBLE_DEVICES=0 python3 -I "$GTB/export_f.py" "$SRC" "$D/params.txt" > "$D/export.log" 2>&1 || { tail -5 "$D/export.log"; exit 1; }
          P=$D/params.txt ;;
    *)    P=$SRC ;;
esac
python3 -I "$GTB/gen_f.py" real --params "$P" --mw 28 --seed "$SEED" --out "$D/vec" | tail -1
"$VL" --binary --timing -j 8 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --Mdir "$D/obj" -o sim ${RQ_DEFS:-} \
    --top-module tb_rq "$RTL/rq_pkg.sv" "$RTL/rq_res.sv" "$RTL/rq_win.sv" "$RTL/rq_fin.sv" "$RTL/rq_mac.sv" "$RTL/rq_lane.sv" \
    "$HERE/tb_rq.sv" > "$D/build.log" 2>&1 || { tail -30 "$D/build.log"; exit 1; }
"$D/obj/sim" +stim="$D/vec/stim.txt" +exp="$D/vec/exp.txt" | tee "$D/sim.log" | grep -E 'RQ_TB|MISMATCH|CONTRACT|Error|error'
grep -q 'RQ_TB .* PASS' "$D/sim.log"
