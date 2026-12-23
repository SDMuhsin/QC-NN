#!/usr/bin/env bash
# Yosys resource estimate [E] of the window former for one geometry (UltraScale+, synth_xilinx -family xcup -nosrl, block RAM inferred; not Vivado):
#   qc18bacc/hw/rd/tb/syn_win.sh <K> <S> <W> <H> <NB> <INB> <NPE>
#   -> LUT / FF / RAMB36 / RAMB18 of the whole win (flattened), then per part (not flattened): the engine logic (win = write bus / pointers,
#      win_fmt former, win_lb input side, win_mk masks), the ring RAMs, and the per-PE parts (win_pbuf registers and RAMs, summed over the NPE PEs).
# Environment: YOSYS_BIN (default /workspace/eda/opt/oss-cad-suite/bin), QB_TB_WORK (log dir root, required).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); RTL=$HERE/../rtl
Y=${YOSYS_BIN:-/workspace/eda/opt/oss-cad-suite/bin}
. "$HERE/win_src.sh"
K=$1; S=$2; W=$3; H=$4; NB=$5; INB=$6; NPE=$7
D=${QB_TB_WORK:?set QB_TB_WORK to a scratch directory}/syn_win_${K}_${S}_${W}_${NB}_${INB}_$NPE
mkdir -p "$D"
SRC="$(win_src "$RTL" "$HERE")"
SRC=${SRC% $HERE/tb_win_drv.sv}
GEN="-G K=$K -G S=$S -G W=$W -G H=$H -G NB=$NB -G INB=$INB -G NPE=$NPE"
RD="plugin -i slang; read_verilog -lib $Y/../share/yosys/xilinx/cells_xtra.v"
RS="read_slang -Wno-undefined-param-override --top win $GEN $SRC"
"$Y/yosys" -q -l "$D/flat.log" -p "$RD; $RS; synth_xilinx -family xcup -top win -flatten -nosrl -noiopad; tee -o $D/flat.stat stat" > /dev/null 2>&1 \
    || { tail -20 "$D/flat.log"; exit 1; }
"$Y/yosys" -q -l "$D/hier.log" -p "$RD; $RS --keep-hierarchy; synth_xilinx -family xcup -top win -nosrl -noiopad; tee -o $D/hier.stat stat" > /dev/null 2>&1 \
    || { tail -20 "$D/hier.log"; exit 1; }
echo "geometry K $K S $S W $W H $H NB $NB INB $INB NPE $NPE; whole win, flattened (cell: count):"
awk '$1 ~ /^[0-9]+$/ && $2 ~ /^(LUT|FD|RAM|SRL|CARRY|DSP)/ {c[$2] += $1} END {for (k in c) print "  " k, c[k]}' "$D/flat.stat" | sort
echo "per part (LUT = LUT1-6, FF = FD*, LUTRAM = RAM32/64*, B36 = RAMB36E2, B18 = RAMB18E2), not flattened:"
awk -f "$HERE/syn_win_parts.awk" "$D/hier.stat" | sort
