#!/usr/bin/env bash
# Yosys resource estimate [E] of the chip rd_chip, UltraScale+ (synth_xilinx -family xcup; not Vivado), for the package DIR/rd_cfg.sv of a gen_chip.py run:
#   qc18bacc/hw/rd/tb/syn_chip.sh <vector dir> glue|full
#   glue: rd_chip with the layer engines (eng_bin, eng_i8, eng_hm) left as black boxes: stem, classifier, links, program path, reset tree
#   full: the whole chip, flattened (hours: not finished locally in 75 min, stuck in memory mapping)
# Prints LUT (logic + distributed RAM / SRL), FF, DSP48E2, RAMB36 / RAMB18, URAM288.  Environment: YOSYS_BIN (default /workspace/eda/opt/oss-cad-suite/bin),
# QB_TB_WORK (log dir root, required).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); RTL=$HERE/../rtl
Y=${YOSYS_BIN:-/workspace/eda/opt/oss-cad-suite/bin}
. "$HERE/chip_src.sh"
DIR=$(cd "$1" && pwd); MODE=$2
D=${QB_TB_WORK:?set QB_TB_WORK to a scratch directory}/syn_chip_$(md5sum < "$DIR/rd_cfg.sv" | cut -c1-8)_$MODE
mkdir -p "$D"
SRC=$(chip_src "$RTL" "$HERE" "$DIR/rd_cfg.sv" | tr "\n" " ")
case "$MODE" in
    glue) OPT="--keep-hierarchy"; BB="blackbox eng_bin* eng_i8* eng_hm*; hierarchy -top rd_chip;" ;;
    full) OPT=""; BB="" ;;
    *) echo "mode glue|full"; exit 2 ;;
esac
"$Y/yosys" -q -l "$D/yosys.log" -p "plugin -i slang; read_verilog -lib $Y/../share/yosys/xilinx/cells_xtra.v; read_slang $OPT -Wno-undefined-param-override --top rd_chip $SRC; $BB \
    synth_xilinx -family xcup -top rd_chip -flatten -noiopad; tee -o $D/stat.txt stat" > "$D/yosys.out" 2>&1 || { tail -20 "$D/yosys.log"; exit 1; }
echo "rd_chip ($MODE), flattened:"
awk 'BEGIN {w["RAM32M16"] = 8; w["RAM64M8"] = 8; w["RAM32M"] = 4; w["RAM64M"] = 4; w["RAM32X1D"] = 2; w["RAM64X1D"] = 2; w["RAM32X1S"] = 1; w["RAM64X1S"] = 1; w["SRL16E"] = 1; w["SRLC32E"] = 1}
    $1 ~ /^[0-9]+$/ && $2 ~ /^LUT[1-6]$/ {lut += $1} $1 ~ /^[0-9]+$/ && $2 ~ /^FD/ {ff += $1} $1 ~ /^[0-9]+$/ && ($2 in w) {lr += $1 * w[$2]}
    $1 ~ /^[0-9]+$/ && $2 == "DSP48E2" {dsp += $1} $1 ~ /^[0-9]+$/ && $2 == "RAMB36E2" {b36 += $1} $1 ~ /^[0-9]+$/ && $2 == "RAMB18E2" {b18 += $1}
    $1 ~ /^[0-9]+$/ && $2 == "URAM288" {ur += $1}
    END {printf "  LUT %d (logic %d + distributed RAM / SRL %d)  FF %d  DSP48E2 %d  RAMB36 %d  RAMB18 %d  URAM288 %d\n", lut + lr, lut, lr, ff, dsp, b36, b18, ur}' "$D/stat.txt"
echo "SYN_LOG $D/yosys.log"
