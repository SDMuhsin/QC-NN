#!/usr/bin/env bash
# Chip bench of the RTL against the program model: export the program + images of a checkpoint, then run the Verilator
# bench of qb_chip.f with the FPGA defines (fpga/run.sh rtlsim) in batches.  Every image: logits exact, per-tile
# cycle_mismatch 0, rtl_end against the model.  Exit status 0 only when the export succeeded and every batch printed its
# final `QB_CHIP_TB ... PASS` line (any other outcome: non-zero, with the offending lines).
#   qc18bacc/hw/tb/run_chip_bench.sh <ckpt> <out dir> <image index>...
# Environment: CACHE (activation cache dir, required); ORDER (item-order file for the exporter; default: the exporter's own
# order); LAT_D (qb_top D the program is exported for; default: compile/rtl_lat.py of the tree, i.e. the RTL's own D, so it
# cannot disagree with the RTL; required for a tree without rtl_lat.py, e.g. 6 for the 41da222 sign-off); BATCH (images per
# rtlsim run, default 6); QB_TREE (repo root to run; default: the tree of this script, e.g. a git archive of an older commit
# with qc18bacc qc18 qc18b qc nn); VERILATOR (default /workspace/eda/opt/verilator/bin/verilator); CUDA_VISIBLE_DEVICES (0).
# Reference runs (E6_s0 checkpoint, <dir> = cache):
#   this tree:  CACHE=<dir> ORDER=qc18bacc/results/p1_order.txt qc18bacc/hw/tb/run_chip_bench.sh $CK $O 60 0 61
#   41da222:    QB_TREE=<archive> LAT_D=6 CACHE=<dir> qc18bacc/hw/tb/run_chip_bench.sh $CK $O 60 0 61
set -euo pipefail
ck=${1:?ckpt}; out=${2:?out dir}; shift 2
[ $# -gt 0 ] || { echo "no images"; exit 1; }
tree=${QB_TREE:-$(cd "$(dirname "$0")/../../.." && pwd)}
export VERILATOR=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}
export CUDA_VISIBLE_DEVICES=${CUDA_VISIBLE_DEVICES:-0}
if [ -n "${LAT_D:-}" ]; then lat=$LAT_D
else lat=$(cd "$tree" && python3 -m qc18bacc.compile.rtl_lat) || { echo "no rtl_lat in $tree: set LAT_D"; exit 1; }
fi
ord=(); [ -z "${ORDER:-}" ] || ord=(--order "$ORDER")
mkdir -p "$(dirname "$out")"
(cd "$tree" && python3 qc18bacc/hw/tb/export_top3.py "$ck" "$out" --cache "${CACHE:?CACHE}" --images "$@" \
    --fc 128 --prm-col --lat-d "$lat" "${ord[@]}") > "$out.export.log" 2>&1 || { tail -n 20 "$out.export.log"; echo "EXPORT FAILED"; exit 1; }
echo "D $lat"; grep -E "static|engine emulation" "$out.export.log" | tail -n 2
b=${BATCH:-6}; n=0; bad=0
while [ $# -gt 0 ]; do
    imgs=(); k=0
    while [ $# -gt 0 ] && [ $k -lt "$b" ]; do imgs+=("$out/img$1"); shift; k=$((k+1)); done
    n=$((n+1))
    "$tree/qc18bacc/fpga/run.sh" rtlsim "$out.rt$n" "$out/prog" "${imgs[@]}" > "$out.rt$n.log" 2>&1 || true
    grep -E "^QB_CHIP img|^QB_CHIP_TB" "$out.rt$n.log" | tail -n 12 | cut -c1-260 || true
    grep -Eq "^QB_CHIP_TB .* PASS$" "$out.rt$n.log" || { echo "BATCH $n: no QB_CHIP_TB PASS line (tail of $out.rt$n.log):"; tail -n 5 "$out.rt$n.log" | cut -c1-200; bad=1; }
done
[ $bad = 0 ] && echo "run_chip_bench: $n batch(es) PASS" || { echo "run_chip_bench: FAIL"; exit 1; }
