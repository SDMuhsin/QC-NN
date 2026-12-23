#!/usr/bin/env bash
# Yosys resource estimate [E] of a layer engine (eng_i8) or of the wide requant lane (rqw_lane), UltraScale+ (synth_xilinx -family xcup; not Vivado):
#   qc18bacc/hw/rd/tb/syn_eng.sh <b6.c1|b6.sc|b6.c2> <npe>     whole engine, flattened (LUT / FF / DSP / B36 / B18 / LUTRAM / SRL), then LUT per part
#   qc18bacc/hw/rd/tb/syn_eng.sh rqw_lane                      one wide lane
# Yosys LUT counts are ~1/0.69 of the routed Vivado number for the int8 PE (Vivado 2,053 LUT vs Yosys 2,992 for lpe_i8, results/rd2_i8_route.md;
# lpe: 2,408 vs 3,194, results/rd1_leaf_route.md): scale the Yosys LUT by the same ratio for a Vivado estimate.
# Environment: YOSYS_BIN (default /workspace/eda/opt/oss-cad-suite/bin), QB_TB_WORK (log dir root).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); RTL=$HERE/../rtl
Y=${YOSYS_BIN:-/workspace/eda/opt/oss-cad-suite/bin}
. "$HERE/win_src.sh"
L=$1
case "$L" in
    b6.c1) TOP=eng_i8; G="-G KIND=0 -G K=3 -G S=2 -G W=8 -G H=8 -G NB=8 -G NL=3 -G NPE=${2:?npe}" ;;
    b6.sc) TOP=eng_i8; G="-G KIND=1 -G K=1 -G S=2 -G W=8 -G H=8 -G NB=8 -G NL=4 -G NPE=${2:?npe}" ;;
    b6.c2) TOP=eng_i8; G="-G KIND=2 -G K=3 -G S=1 -G W=4 -G H=4 -G NB=16 -G NL=3 -G NPE=${2:?npe}" ;;
    rqw_lane) TOP=rqw_lane; G="" ;;
    *) echo "unknown layer $L"; exit 2 ;;
esac
D=${QB_TB_WORK:-/tmp/${USER:-$(id -un)}/qc18bacc/rd}/syn_${L}_${2:-1}
mkdir -p "$D"
PE="$RTL/lpe_i8_seq.sv $RTL/lpe_mem.sv $RTL/lpe_sel.sv $RTL/lpe_i8_dsp.sv $RTL/lpe_i8_acc.sv $RTL/lpe_i8.sv $RTL/lpe_i8_chain.sv"
RQ="$RTL/rqw_pkg.sv $RTL/rqw_mac.sv $RTL/rqw_rnd.sv $RTL/rqw_fin.sv $RTL/rqw_lane.sv"
ENG="$RTL/eng_bcast.sv $RTL/eng_pg.sv $RTL/eng_col.sv $RTL/eng_res.sv $RTL/eng_fifo.sv $RTL/eng_lane.sv $RTL/eng_out.sv $RTL/eng_i8.sv"
WIN=$(win_src "$RTL" "$HERE" | sed "s# $HERE/tb_win_drv.sv##")
if [ "$TOP" = rqw_lane ]; then SRC="$RQ"; else SRC="$PE $RQ $WIN $ENG"; fi
RD="plugin -i slang; read_verilog -lib $Y/../share/yosys/xilinx/cells_xtra.v"
RS="read_slang -Wno-undefined-param-override --top $TOP $G $SRC"
"$Y/yosys" -q -l "$D/flat.log" -p "$RD; $RS; synth_xilinx -family xcup -top $TOP -flatten -noiopad; tee -o $D/flat.stat stat" > /dev/null 2>&1 \
    || { tail -20 "$D/flat.log"; exit 1; }
echo "$L whole design, flattened (cell: count):"
awk '$1 ~ /^[0-9]+$/ && $2 ~ /^(LUT|FD|RAM|SRL|CARRY|DSP|MUXF)/ {c[$2] += $1} END {for (k in c) print "  " k, c[k]}' "$D/flat.stat" | sort
if [ "$TOP" = eng_i8 ]; then
    "$Y/yosys" -q -l "$D/hier.log" -p "$RD; $RS --keep-hierarchy; synth_xilinx -family xcup -top $TOP -noiopad; tee -o $D/hier.stat stat" > /dev/null 2>&1 \
        || { tail -20 "$D/hier.log"; exit 1; }
    echo "LUT1-6 / FF / DSP48E2 / RAMB36 per module (not flattened, one instance each):"
    awk '/^=== / {name = $2} NF == 2 && $1 ~ /^[0-9]+$/ && $2 ~ /^LUT[1-6]$/ {l[name] += $1} NF == 2 && $1 ~ /^[0-9]+$/ && $2 ~ /^FD/ {f[name] += $1} NF == 2 && $1 ~ /^[0-9]+$/ && $2 == "DSP48E2" {d[name] += $1} NF == 2 && $1 ~ /^[0-9]+$/ && $2 == "RAMB36E2" {b[name] += $1} /design hierarchy/ {exit} END {for (k in l) print "  " k, "LUT", l[k], "FF", f[k] + 0, "DSP", d[k] + 0, "B36", b[k] + 0}' "$D/hier.stat" | sort
fi
