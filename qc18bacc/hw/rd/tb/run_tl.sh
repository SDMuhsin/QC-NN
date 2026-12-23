#!/usr/bin/env bash
# Exhaustive bench of the threshold lane eng_tl (every threshold x both directions x every raw sum, tb_tl.sv): prints TL_TB PASS or FAIL.  Environment: QB_TB_WORK (build dir root, required), VERILATOR.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
W=${QB_TB_WORK:?set QB_TB_WORK to a scratch directory}/tl
VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}
mkdir -p "$W"
"$VL" --binary --timing -Wno-fatal -Mdir "$W/obj" --top-module tb_tl "$HERE/../rtl/eng_tl.sv" "$HERE/tb_tl.sv" > "$W/build.log" 2>&1
"$W/obj/Vtb_tl" | tee "$W/run.log" | grep TL_TB
grep -q "TL_TB PASS" "$W/run.log"
