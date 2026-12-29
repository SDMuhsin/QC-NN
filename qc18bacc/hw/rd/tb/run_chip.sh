#!/usr/bin/env bash
# Whole-network Verilator bench of the chip rd_chip (tb_chip.sv) on the vectors of gen_chip.py (the package DIR/rd_cfg.sv of that run is compiled in):
#   qc18bacc/hw/rd/tb/run_chip.sh <vector dir>      exit status 0 = PASS (every tapped stream exact, every logit and class equal, err low)
# Plusargs (CHIP_PLUSARGS): +bp=PERCENT logit back-pressure, +pace=N pixel input paced to one image per N cycles (FIFO sizing run).
# Environment: QB_TB_WORK (build dir root, required), VERILATOR.  Prints the TAP / CHIP_TB / CYC lines and the FIFO occupancy table (FIFO lines).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); RTL=$HERE/../rtl
. "$HERE/chip_src.sh"
VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}
DIR=$(cd "$1" && pwd)
BUILD=$(md5sum < "$DIR/rd_cfg.sv" | cut -c1-8)
WORK=${QB_TB_WORK:?set QB_TB_WORK to a scratch directory}/chip_$BUILD
mkdir -p "$WORK"
SRC="$(chip_src "$RTL" "$HERE" "$DIR/rd_cfg.sv" | tr "\n" " ") $HERE/dsp48e2_model.sv"
TB="$HERE/tb_tap.sv $HERE/tb_fmon.sv $HERE/tb_chip.sv"
if [ ! -x "$WORK/obj/sim" ] || [ -n "$(find "$RTL" "$HERE/tb_chip.sv" "$HERE/tb_tap.sv" "$HERE/tb_fmon.sv" -newer "$WORK/obj/sim" -print -quit)" ]; then
    "$VL" --binary --timing -j 16 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNOPTFLAT -Wno-MULTIDRIVEN --Mdir "$WORK/obj" -o sim \
        --top-module tb_chip $SRC $TB > "$WORK/build.log" 2>&1 || { grep -E '%Error' "$WORK/build.log" | head -30; exit 1; }
fi
LOG=$WORK/sim_$(basename "$DIR").log
"$WORK/obj/sim" +dir="$DIR" ${CHIP_PLUSARGS:-} > "$LOG" 2>&1 || true
grep -E 'TAP .* FAIL|CHIP_TB|CYC|CLASS MISMATCH|Error|error|Fatal|%Warning-ASSERT' "$LOG" | head -60
echo "TAPS $(grep -c 'TAP .* PASS' "$LOG") PASS, $(grep -c 'TAP .* FAIL' "$LOG") FAIL"
echo "CHIP_LOG $LOG"
grep -q 'CHIP_TB PASS' "$LOG" && ! grep -qE 'TAP .* FAIL|Error|Fatal' "$LOG"
