#!/usr/bin/env bash
# Image-to-logits streaming bench of qb_chip (R3c; Verilator 5.050 --binary) on vectors of export_top3.py:
#   qc18bacc/hw/tb/run_tb_chip.sh build                       build in $QB_TB_WORK/qb_chip$QBT_TAG (QBT_DEFS: mutants)
#   qc18bacc/hw/tb/run_tb_chip.sh run <prog dir> <imgdir>...  stream the images back to back (one program load); log <prog dir>/../
#       sim_chip$QBT_TAG.log, logits <imgdir>/logits_rtl$QBT_TAG.txt; with QBT_OUT=<dir> both go to <dir> (sim_chip$QBT_TAG.log,
#       logits_img<i>$QBT_TAG.txt: concurrent runs on one prog dir); exit status = the simulator's
# R4: QBT_TECH=1 builds the macro-mapped RTL (asic/tech/qb_chip_tech.f defines + qb_mem_tech.sv) on the local pin models
#     asic/tech/qb_mem_arm_beh.sv.  QBT_VFLAGS: extra Verilator flags (R4 power: --trace-saif with QBT_DEFS=+define+QBT_SAIF).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); RTL=$HERE/../rtl
VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}
WORK=${QB_TB_WORK:-/tmp/${USER:-$(id -un)}/qc18bacc/tb}/qb_chip${QBT_TAG:-}
TECH=()
[ "${QBT_TECH:-0}" = 1 ] && TECH=(+define+QB_TECH+QB_SEQ_NT=640+QB_SEQ_NLT=320+QB_SEQ_DSCM=1 "$HERE/../../asic/tech/qb_mem_tech.sv" "$HERE/../../asic/tech/qb_mem_arm_beh.sv")
# R4b: QBT_TECH=2 = the R4b tech build (defines of asic/tech/qb_chip_tech_r4b.f)
[ "${QBT_TECH:-0}" = 2 ] && TECH=($(grep '^+define' "$HERE/../../asic/tech/qb_chip_tech_r4b.f") "$HERE/../../asic/tech/qb_mem_tech.sv" "$HERE/../../asic/tech/qb_mem_arm_beh.sv")
case "$1" in
build) mkdir -p "$WORK"
       "$VL" --binary -j 16 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --Mdir "$WORK/obj" -o sim ${QBT_DEFS:-} ${QBT_VFLAGS:-} \
           --top-module tb_qb_chip "$RTL/qb_rtree.sv" "$RTL/qb_lane_f.sv" "$RTL/qb_dec.sv" "$RTL/qb_core.sv" "$RTL/qb_act_net.sv" \
           "$RTL/qb_act.sv" "$RTL/qb_act2_net.sv" "$RTL/qb_act2.sv" "$RTL/qb_seq.sv" "$RTL/qb_seq_rt.sv" "$RTL/qb_top.sv" "$RTL/qb_head.sv" \
           "$RTL/qb_chip.sv" ${TECH[@]+"${TECH[@]}"} "$HERE/tb_qb_chip.sv" > "$WORK/build.log" 2>&1 || { grep -E "%Error" "$WORK/build.log" | head -30; exit 1; }
       echo "QB_CHIP_BUILD_OK $WORK" ;;
run)   shift; P=$1; shift; i=0; A=()
       for d in "$@"; do A+=("+dir$i=$d"); i=$((i + 1)); done
       L=${QBT_OUT:-$P/..}/sim_chip${QBT_TAG:-}.log; rc=0; rm -f "$L"
       "$WORK/obj/sim" +prog="$P" +n=$i ${QBT_TAG:+"+tag=$QBT_TAG"} ${QBT_OUT:+"+out=$QBT_OUT"} "${A[@]}" > "$L" 2>&1 || rc=$?
       grep -m 60 -E 'QB_CHIP|MISMATCH|Error|error|fatal' "$L" || true
       exit $rc ;;
*)     sed -n '2,4p' "$0"; exit 1 ;;
esac
