#!/usr/bin/env bash
# Acceptance of a trained qc18b checkpoint on the unchanged qc18bacc flow (val split only, never the test set).
#   qcacc65/accept.sh RUN_DIR OUT_DIR [IMG...]      (default images 60 0 61; >= 2 distinct images)
# RUN_DIR holds best.pt and the log (log.txt / train.log, with the binact= line); read, never written.
# Steps (stop at the first failure): 1 verify_bin  2 golden_p2 (val acc)  3 compile.program --golden p2
#   4 export_top3 (--fc 128 --prm-col --lat-d 6)  5 Verilator RTL sim of the FPGA configuration (qc18bacc/fpga/run.sh rtlsim)
#   6 export_top3 --check (bit-exact logits).  Final line: QCACC65_ACCEPT PASS <RUN_DIR>.
# Env: GPU (CUDA device index, default 0).  Everything written lands under OUT_DIR (work dir OUT_DIR/tb), which must be
#   fresh: the export cache is keyed by the run name, not by the checkpoint.
set -euo pipefail
[ $# -ge 2 ] || { sed -n '2,3p' "$0"; exit 2; }
RUN=$(realpath "$1"); OUT=$(realpath -m "$2"); shift 2
IMGS=("$@"); [ ${#IMGS[@]} -gt 0 ] || IMGS=(60 0 61)
ROOT=$(cd "$(dirname "$0")/.." && pwd); cd "$ROOT"
export CUDA_VISIBLE_DEVICES=${GPU:-0} QB_TB_WORK=$OUT/tb
VEC=$OUT/vec; CACHE=$OUT/cache; LOGS=$OUT/logs
[ ! -e "$CACHE" ] || { echo "OUT_DIR $OUT holds the export cache of an earlier run (keyed by the run name): use a fresh OUT_DIR"; exit 2; }
mkdir -p "$VEC" "$CACHE" "$LOGS" "$QB_TB_WORK"
EXP=(python3 qc18bacc/hw/tb/export_top3.py "$RUN/best.pt" "$VEC" --cache "$CACHE" --images "${IMGS[@]}" --fc 128 --prm-col)

step() {  # step <name> <logfile> <cmd...>: run, keep the full log, print wall time and the last line
    local n=$1 l=$LOGS/$2.log t=$SECONDS; shift 2
    "$@" > "$l" 2>&1 || { echo "STEP $n FAIL (log $l)"; tail -n 5 "$l"; exit 1; }
    echo "STEP $n OK $((SECONDS - t)) s: $(tail -n 1 "$l")"
}
step verify_bin 1_verify python3 -m qc18b.verify_bin "$RUN/best.pt"
grep -qx 'VERIFY PASS' "$LOGS/1_verify.log" || { echo "STEP verify_bin FAIL: no 'VERIFY PASS' line"; exit 1; }
step golden_p2 2_golden python3 -m qc18bacc.golden_p2 "$RUN/best.pt"
step compile 3_compile python3 -m qc18bacc.compile.program "$RUN/best.pt" --golden p2
step export 4_export "${EXP[@]}" --lat-d 6
IMGDIRS=(); for i in "${IMGS[@]}"; do IMGDIRS+=("$VEC/img$i"); done
step rtlsim 5_rtlsim qc18bacc/fpga/run.sh rtlsim "$OUT/fpga" "$VEC/prog" "${IMGDIRS[@]}"
grep -q '^QB_CHIP_TB images .* PASS$' "$OUT/fpga/rtlsim/sim_chip_fpga_rtl.log" || { echo "STEP rtlsim FAIL: no bench PASS line"; exit 1; }
# the check reads <imgdir>/logits_rtl.txt; the bench (tag _fpga_rtl) wrote logits_img<k>_fpga_rtl.txt in the order of the images
k=0; for d in "${IMGDIRS[@]}"; do cp "$OUT/fpga/rtlsim/logits_img${k}_fpga_rtl.txt" "$d/logits_rtl.txt"; k=$((k + 1)); done
step check 6_check "${EXP[@]}" --check
echo "QCACC65_ACCEPT PASS $RUN"
