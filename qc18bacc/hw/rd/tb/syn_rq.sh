#!/usr/bin/env bash
# Yosys resource estimate of rq_lane for UltraScale+ ([E]: Yosys / ABC LUT mapping, not Vivado; -nowidelut: no MUXF7/8 counted
# as free logic; a 3-operand add costs ~2 LUT per bit here, Vivado maps it to 1 LUT6_2 per bit):
#   qc18bacc/hw/rd/tb/syn_rq.sh [top]      cell counts of the flattened design, then the LUT count per submodule
# Environment: YOSYS (default /workspace/eda/opt/oss-cad-suite/bin/yosys), QB_TB_WORK (log dir root, required).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); RTL=$HERE/../rtl
YS=${YOSYS:-/workspace/eda/opt/oss-cad-suite/bin/yosys}
TOP=${1:-rq_lane}
D=${QB_TB_WORK:?set QB_TB_WORK to a scratch directory}/syn_$TOP; mkdir -p "$D"
RD="read_verilog -sv $RTL/rq_pkg.sv $RTL/rq_res.sv $RTL/rq_win.sv $RTL/rq_fin.sv $RTL/rq_mac.sv $RTL/rq_lane.sv"
"$YS" -q -l "$D/flat.log" -p "$RD; synth_xilinx -family xcup -top $TOP -flatten -noiopad -nowidelut; stat" > /dev/null 2>&1
"$YS" -q -l "$D/hier.log" -p "$RD; synth_xilinx -family xcup -top $TOP -noiopad -nowidelut; tee -o $D/stat.txt stat" > /dev/null 2>&1
echo "flat (cell: count):"
awk -v top="$TOP" '$0 == "=== " top " ===" {delete c; on = 1; next} /^=== / {on = 0} on && NF == 2 && $1 ~ /^[0-9]+$/ && $2 ~ /^(LUT|CARRY|DSP|FD|SRL|RAM)/ {c[$2] += $1} END {for (k in c) print "  " k, c[k]}' "$D/flat.log" | sort
echo "LUT per module (not flattened):"
awk '/^=== / {name = $2} NF == 2 && $1 ~ /^[0-9]+$/ && $2 ~ /^LUT[0-9]/ {n[name] += $1} /design hierarchy/ {exit} END {for (k in n) print "  " k, n[k]}' "$D/stat.txt" | sort
