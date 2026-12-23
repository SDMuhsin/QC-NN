#!/usr/bin/env bash
# Yosys resource estimate of a leaf PE (no Vivado needed):  qc18bacc/hw/rd/tb/synth_yosys.sh lpe | lpe_i8 [extra yosys commands]
#   -> LUT / FF / DSP / B36 of synth_xilinx -family xcup (flattened; block RAM inferred, the DSP48E2 of lpe_i8_dsp kept as the instantiated
#   primitive: the Xilinx cell library blackbox cells_xtra.v is read first), printed as a stat summary; the full log is $WORK/yosys_<top>.log.
# The numbers are an [E]stimate: Yosys maps and packs LUTs differently from Vivado (compare lpe: Yosys vs the routed Vivado number).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); RTL=$HERE/../rtl
Y=${YOSYS_BIN:-/workspace/eda/opt/oss-cad-suite/bin}
WORK=${QB_TB_WORK:?set QB_TB_WORK to a scratch directory}
mkdir -p "$WORK"
TOP=$1
case "$TOP" in
    lpe)    SRC="$RTL/lpe_seq.sv $RTL/lpe_mem.sv $RTL/lpe_sel.sv $RTL/lpe_acc.sv $RTL/lpe.sv" ;;
    lpe_i8) SRC="$RTL/lpe_i8_seq.sv $RTL/lpe_mem.sv $RTL/lpe_sel.sv $RTL/lpe_i8_dsp.sv $RTL/lpe_i8_acc.sv $RTL/lpe_i8.sv" ;;
    *) echo "unknown top $TOP"; exit 2 ;;
esac
"$Y/yosys" -p "plugin -i slang; read_verilog -lib $Y/../share/yosys/xilinx/cells_xtra.v; read_slang -Wno-undefined-param-override --top $TOP $SRC; synth_xilinx -family xcup -top $TOP -flatten ${2:-}; tee -o $WORK/yosys_$TOP.stat stat" > "$WORK/yosys_$TOP.log" 2>&1 || { tail -20 "$WORK/yosys_$TOP.log"; exit 1; }
grep -E "^ +[0-9]+ +(LUT[0-9]|FDRE|FDSE|FDCE|FDPE|DSP48E2|RAMB36E2|RAMB18E2|RAM[0-9A-Z]+|SRL[0-9A-Z]+|CARRY8|MUXF[0-9]|\\$)|Number of cells|Error|ERROR" "$WORK/yosys_$TOP.stat" || true
