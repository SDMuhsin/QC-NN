#!/usr/bin/env bash
# Bit-exact self-check of qf_fx + a chain of qf_pe against gen.py:
#   fp16acc/hw/tb/run_tb.sh [N] [seed] [NPE] [KB/MW/ACC_W ...]
# N random cycles after the directed sections (default 20000), NPE PEs (default 2), one configuration per KB/MW/ACC_W
# (default 9/40/52 8/44/50: the adder tree of KB 9 has groups of 3 and 1 only, that of KB 8 also a group of 2; ACC_W 50
# is below the tree sum width 51 of KB 8 / MW 44).
#   RTL (default): per configuration a Verilator 5.050 --binary build of ../rtl/qf_pe.f + tb_qf_pe.f (bench parameters -G).
#   Netlist (QB_FPGA_BENCH set: qc18bacc/fpga/run.sh blocksim, fp16acc/fpga/README.md): no build; "$QB_FPGA_BENCH"
#     <plusarg>... runs the bench compiled with the routed netlist, whose configuration and NPE are fixed: [N] [seed] only.
# Both modes ask the compiled bench for its configuration and latency (+cfg: QF_PE_CFG line) and give those to gen.py,
# then run it on the vectors.  Work dir QB_FPGA_OUT (netlist mode) or QF_TB_WORK (kept), else a fresh mktemp directory
# under fp16acc/hw/tb, removed on exit.  Prints per configuration gen.py's coverage line and the bench's
# "QF_PE_TB ... PASS|FAIL" line; exit status non-zero unless every configuration passes.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}
n=${1:-20000} seed=${2:-1} npe=${3:-2}
if [ $# -gt 3 ]; then cfgs=("${@:4}"); else cfgs=(9/40/52 8/44/50); fi
if [ -n "${QB_FPGA_BENCH:-}" ]; then
    [ $# -le 2 ] || { echo "QF_PE_TB netlist mode: [N] [seed] only (configuration and NPE are those compiled)"; exit 1; }
    d=${QB_FPGA_OUT:?QB_FPGA_OUT}; mkdir -p "$d"
elif [ -n "${QF_TB_WORK:-}" ]; then
    d=$QF_TB_WORK; mkdir -p "$d"
else
    d=$(mktemp -d "$HERE/work.XXXXXX"); trap 'rm -rf "$d"' EXIT
fi

# flist <file list>: its sources, absolute (comments // and blank lines skipped)
flist() { sed 's#//.*##' "$1" | while read -r f; do [ -z "$f" ] || realpath -e "$(dirname "$1")/$f"; done; }

# check <work dir> <bench command>...: the bench's configuration -> gen.py -> the bench on the vectors; its exit status
check() {
    local w=$1 c rc; shift
    c=$("$@" +cfg 2>&1) || { echo "QF_PE_TB the bench +cfg exit status non-zero"; return 1; }
    c=$(sed -n 's/^QF_PE_CFG kb \([0-9]*\) mw [0-9]* acc_w \([0-9]*\) npe \([0-9]*\) lat \([0-9]*\)$/\1 \2 \3 \4/p' <<< "$c")
    [ -n "$c" ] || { echo "QF_PE_TB no QF_PE_CFG line from the bench"; return 1; }
    read -r kb accw np lat <<< "$c"
    python3 -I "$HERE/gen.py" --lat "$lat" --kb "$kb" --accw "$accw" --npe "$np" --n "$n" --seed "$seed" --out "$w/vec" || return 1
    rc=0; "$@" +stim="$w/vec/stim.txt" +exp="$w/vec/exp.txt" > "$w/sim.log" 2>&1 || rc=$?
    grep -m 20 -E 'QF_PE_TB|MISMATCH|Error|error' "$w/sim.log" || true
    return $rc
}

if [ -n "${QB_FPGA_BENCH:-}" ]; then
    check "$d" "$QB_FPGA_BENCH"
    exit
fi
mapfile -t srcs < <({ flist "$HERE/../rtl/qf_pe.f"; flist "$HERE/tb_qf_pe.f"; } | awk '!s[$0]++')
bad=0
for cf in "${cfgs[@]}"; do
    [[ $cf =~ ^([0-9]+)/([0-9]+)/([0-9]+)$ ]] || { echo "QF_PE_TB configuration '$cf' is not KB/MW/ACC_W"; exit 1; }
    w=$d/cfg_${cf//\//_}; mkdir -p "$w"
    echo "QF_PE_RUN KB/MW/ACC_W $cf NPE $npe"
    "$VL" --binary -j 8 -Wno-fatal -Werror-USERFATAL --Mdir "$w/obj" -o sim -GKB="${BASH_REMATCH[1]}" -GMW="${BASH_REMATCH[2]}" \
        -GACC_W="${BASH_REMATCH[3]}" -GNPE="$npe" --top-module tb_qf_pe "${srcs[@]}" > "$w/build.log" 2>&1 ||
        { tail -20 "$w/build.log"; bad=$((bad + 1)); continue; }
    check "$w" "$w/obj/sim" || bad=$((bad + 1))
done
[ $bad = 0 ]
