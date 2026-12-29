#!/usr/bin/env bash
# Yosys resource estimate [E] of a binary layer engine (eng_bin) or the head stage (eng_hm), UltraScale+ (synth_xilinx -family xcup; not Vivado), for the generics of a vector dir of export_bin.py:
#   qc18bacc/hw/rd/tb/syn_bin.sh <vector dir>        whole engine, flattened: LUT (logic + distributed RAM / SRL), FF, DSP48E2, RAMB36 / RAMB18
# Yosys LUT counts are ~1/0.69 of the routed Vivado number for the PE (lpe: Vivado 2,408 vs Yosys 3,194, results/rd1_leaf_route.md): scale by the same ratio for a Vivado estimate.
# SYN_HIER=1 adds the per-module table (hierarchy kept, not optimised across modules: an upper bound per module, slow).  Environment: YOSYS_BIN (default /workspace/eda/opt/oss-cad-suite/bin), QB_TB_WORK (log dir root, required).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); RTL=$HERE/../rtl
Y=${YOSYS_BIN:-/workspace/eda/opt/oss-cad-suite/bin}
. "$HERE/win_src.sh"
. "$HERE/eng_src.sh"
DIR=$1
G=$(sed 's/-G/-G /g' "$DIR/gen.txt"); TB=$(cat "$DIR/top.txt")
if [ "$TB" = tb_hm ]; then TOP=eng_hm; else TOP=eng_bin; fi
D=${QB_TB_WORK:?set QB_TB_WORK to a scratch directory}/syn_$(basename "$DIR")
mkdir -p "$D"
PE="$RTL/lpe_seq.sv $RTL/lpe_mem.sv $RTL/lpe_sel.sv $RTL/lpe_acc.sv $RTL/lpe.sv $RTL/lpe_chain.sv"
WIN=$(win_src "$RTL" "$HERE" | sed "s# $HERE/tb_win_drv.sv##")
SRC="$PE $(lane_src "$RTL") $WIN $(eng_src "$RTL") $RTL/eng_bl.sv $RTL/eng_tl.sv $RTL/eng_bits.sv $RTL/eng_bin.sv $RTL/eng_hm.sv"
RD="plugin -i slang; read_verilog -lib $Y/../share/yosys/xilinx/cells_xtra.v"
RS="read_slang -Wno-undefined-param-override --top $TOP $G $SRC"
"$Y/yosys" -q -l "$D/flat.log" -p "$RD; $RS; synth_xilinx -family xcup -top $TOP -flatten -noiopad; tee -o $D/flat.stat stat" > "$D/flat.out" 2>&1 \
    || { tail -20 "$D/flat.log"; exit 1; }
echo "$(basename "$DIR") $TOP whole design, flattened:"
awk 'BEGIN {w["RAM32M16"] = 8; w["RAM64M8"] = 8; w["RAM32M"] = 4; w["RAM64M"] = 4; w["RAM32X1D"] = 2; w["RAM64X1D"] = 2; w["RAM32X1S"] = 1; w["RAM64X1S"] = 1; w["SRL16E"] = 1; w["SRLC32E"] = 1}
    $1 ~ /^[0-9]+$/ && $2 ~ /^LUT[1-6]$/ {lut += $1} $1 ~ /^[0-9]+$/ && $2 ~ /^FD/ {ff += $1} $1 ~ /^[0-9]+$/ && ($2 in w) {lr += $1 * w[$2]}
    $1 ~ /^[0-9]+$/ && $2 == "DSP48E2" {dsp += $1} $1 ~ /^[0-9]+$/ && $2 == "RAMB36E2" {b36 += $1} $1 ~ /^[0-9]+$/ && $2 == "RAMB18E2" {b18 += $1}
    END {printf "  LUT %d (logic %d + distributed RAM / SRL %d)  FF %d  DSP48E2 %d  RAMB36 %d  RAMB18 %d\n", lut + lr, lut, lr, ff, dsp, b36, b18}' "$D/flat.stat"
if [ -n "${SYN_HIER:-}" ]; then
    "$Y/yosys" -q -l "$D/hier.log" -p "$RD; $RS --keep-hierarchy; synth_xilinx -family xcup -top $TOP -noiopad; tee -o $D/hier.stat stat" > "$D/hier.out" 2>&1 \
        || { tail -20 "$D/hier.log"; exit 1; }
    echo "per module type (not flattened; instances x LUT (logic) / distributed RAM + SRL LUT / FF / DSP48E2 / RAMB36 / RAMB18 of one instance, own cells only):"
    awk 'BEGIN {w["RAM32M16"] = 8; w["RAM64M8"] = 8; w["RAM32M"] = 4; w["RAM64M"] = 4; w["RAM32X1D"] = 2; w["RAM64X1D"] = 2; w["RAM32X1S"] = 1; w["RAM64X1S"] = 1; w["SRL16E"] = 1; w["SRLC32E"] = 1}
        /^=== / {name = $2; sub(/\$.*/, "", name); inst[name]++; cur = name; seen[$2] = 1; next} /design hierarchy/ {exit} NF == 2 && $1 ~ /^[0-9]+$/ {if ($2 ~ /^LUT[1-6]$/) l[$2 SUBSEP "x", cur] += 0; if ($2 ~ /^LUT[1-6]$/) L[cur] += $1; if ($2 in w) R[cur] += $1 * w[$2]; if ($2 ~ /^FD/) F[cur] += $1; if ($2 == "DSP48E2") D[cur] += $1; if ($2 == "RAMB36E2") B[cur] += $1; if ($2 == "RAMB18E2") C[cur] += $1}
        END {for (k in inst) printf "  %-14s x%-3d LUT %-6d (+ RAM / SRL %-5d) FF %-6d DSP %-3d B36 %-3d B18 %d\n", k, inst[k], L[k] / inst[k], R[k] / inst[k], F[k] / inst[k], D[k] / inst[k], B[k] / inst[k], C[k] / inst[k]}' "$D/hier.stat" | sort
fi
