#!/usr/bin/env bash
# Directed bench of the qb_act2 line buffers and loader arbiter (tb_qba2_lb.sv; Verilator 5.050 --binary):
#   qc18bacc/hw/tb/run_tb_lb.sh        build in $QB_TB_WORK/qb_lb$QBL_TAG (QBL_DEFS: mutants QBA2_MUT_ARB, QBA2_MUT_ARB1) and run;
#                                      prints the QB_LB_TB line, exit status 0 = PASS
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); RTL=$HERE/../rtl
VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}
WORK=${QB_TB_WORK:-/tmp/${USER:-$(id -un)}/qc18bacc/tb}/qb_lb${QBL_TAG:-}
mkdir -p "$WORK"
"$VL" --binary -j 16 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --Mdir "$WORK/obj" -o sim ${QBL_DEFS:-} \
    --top-module tb_qba2_lb "$RTL/qb_rep.sv" "$RTL/qb_act_net.sv" "$RTL/qb_act.sv" "$RTL/qb_act2_net.sv" "$RTL/qb_act2.sv" \
    "$HERE/tb_qba2_lb.sv" > "$WORK/build.log" 2>&1 || { tail -30 "$WORK/build.log"; exit 1; }
"$WORK/obj/sim" | tee "$WORK/sim.log" | grep -m 20 -E 'QB_LB_TB'
grep -q 'QB_LB_TB phases .* PASS$' "$WORK/sim.log"
