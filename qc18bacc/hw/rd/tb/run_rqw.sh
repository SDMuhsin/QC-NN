#!/usr/bin/env bash
# Bit-exact bench of the wide requant lane rqw_lane against program.lane_w (every channel of b6.c1 / b6.sc / b6.c2 at the worst-case ends and inside
# its accumulator domain, plus synthetic rows over the whole contract range), Verilator --binary:
#   qc18bacc/hw/rd/tb/run_rqw.sh <best.pt> <tag> [seed]      exit status 0 = PASS
# The vectors (gen_rqw.py, GPU 0) are cached in $QB_TB_WORK/rqw_<tag>/vec.  Environment: QB_TB_WORK (build dir root, default /tmp/$USER/qc18bacc/rd),
# VERILATOR, RQW_DEFS (extra defines for a seeded fault, e.g. -DRQW_MUT_CARRY: the bench must then FAIL; the list is in rqw_suite.sh).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); RTL=$HERE/../rtl
VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}
CK=$1 TAG=$2 SEED=${3:-1}
D=${QB_TB_WORK:-/tmp/${USER:-$(id -un)}/qc18bacc/rd}/rqw_$TAG; mkdir -p "$D"
[ -s "$D/vec/stim.txt" ] || CUDA_VISIBLE_DEVICES=0 python3 -I "$HERE/gen_rqw.py" "$CK" "$D/vec" --seed "$SEED" | tail -1
O=$D/obj${RQW_DEFS:+_$(echo "$RQW_DEFS" | tr -c 'A-Za-z0-9\n' _)}
"$VL" --binary --timing -j 8 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --Mdir "$O" -o sim ${RQW_DEFS:-} \
    --top-module tb_rqw "$RTL/rqw_pkg.sv" "$RTL/rqw_mac.sv" "$RTL/rqw_rnd.sv" "$RTL/rqw_fin.sv" "$RTL/rqw_lane.sv" "$HERE/tb_rqw.sv" > "$O.build.log" 2>&1 \
    || { tail -30 "$O.build.log"; exit 1; }
"$O/sim" +stim="$D/vec/stim.txt" +exp="$D/vec/exp.txt" | tee "$O.sim.log" | grep -E 'RQW_TB|MISMATCH|Error|error'
grep -q 'RQW_TB .* PASS' "$O.sim.log"
