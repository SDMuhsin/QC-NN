#!/usr/bin/env bash
# Yosys resource estimate of a leaf PE (no Vivado needed):  qc18bacc/hw/rd/tb/synth_yosys.sh lpe | lpe_i8 [extra yosys commands]
#   -> LUT / FF / DSP / B36 of synth_xilinx -family xcup (flattened; DSP48E2 and block RAM inferred), printed as a stat summary.
# The numbers are an [E]stimate: Yosys maps and packs LUTs differently from Vivado (compare lpe: Yosys vs the routed Vivado number).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); RTL=$HERE/../rtl
Y=${YOSYS_BIN:-/workspace/eda/opt/oss-cad-suite/bin}
TOP=$1
case "$TOP" in
    lpe)    SRC="$RTL/lpe_seq.sv $RTL/lpe_mem.sv $RTL/lpe_sel.sv $RTL/lpe_acc.sv $RTL/lpe.sv" ;;
    lpe_i8) SRC="$RTL/lpe_i8_seq.sv $RTL/lpe_mem.sv $RTL/lpe_sel.sv $RTL/lpe_i8_acc.sv $RTL/lpe_i8.sv" ;;
    *) echo "unknown top $TOP"; exit 2 ;;
esac
"$Y/yosys" -q -p "plugin -i slang; read_slang --top $TOP $SRC; synth_xilinx -family xcup -top $TOP -flatten ${2:-}; tee -o /dev/stdout stat" 2>&1 \
    | grep -E "^ +[0-9]+ +(LUT[0-9]|FDRE|FDSE|FDCE|FDPE|DSP48E2|RAMB36E2|RAMB18E2|RAM[0-9A-Z]+|SRL[0-9A-Z]+|CARRY8|MUXF[0-9]|\\$)|Number of cells|Error|ERROR" || true
