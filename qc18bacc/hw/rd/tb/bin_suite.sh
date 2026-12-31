#!/usr/bin/env bash
# Binary layer-engine suite on real E6 data: every binary conv pass of the network (b0 - b5, b7: c1, c2, sc) on eng_bin with the PE count of the rdpipe plan at T = 3,628,
# 8 test images back to back, full-width compare with dataflow.do_pass; then the seeded faults (wrong lane row, wrong threshold, dropped residual, merge drop, wrong stride phase, threshold direction ignored, wrong read address of the map assembler), which must FAIL.
#   CUDA_VISIBLE_DEVICES=0 qc18bacc/hw/rd/tb/bin_suite.sh RUN/best.pt <scratch dir> [images]    exit status 0 = every nominal run PASS and every fault FAILs
# Prints per layer: PE count, lanes per PE, cycles per image of the bench (image intervals), mismatches.  Environment: QB_TB_WORK, BIN_PLUSARGS (e.g. +bp=30).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
CK=$1; S=$2; IMG=${3:-8}
mkdir -p "$S"
fail=0
for l in b6.hm b0.c1 b0.c2 b1.c1 b1.c2 b2.c1 b2.sc b2.c2 b3.c1 b3.c2 b4.c1 b4.sc b4.c2 b5.c1 b5.c2 b7.c1 b7.c2; do
    d=$S/${l//./_}
    python3 "$HERE/export_bin.py" "$CK" "$d" --layer "$l" --images "$IMG" > "$d.export.log" 2>&1 || { echo "FAIL export $l"; tail -3 "$d.export.log"; fail=1; continue; }
    if "$HERE/run_bin.sh" "$d" > "$d/run.log" 2>&1; then r=PASS; else r=FAIL; fail=1; fi
    echo "$r $l: $(grep -o '\(npe [0-9]* \)\?nl [0-9]*' "$d/run.log" | head -1), $(grep -o 'mismatches [0-9]*' "$d/run.log" | head -1), $(grep CYC "$d/run.log" | grep -o '[0-9.]* cycles per image'), intervals $(grep '^IMG' "$d/run.log" | grep -o 'interval to image [0-9]*: [0-9]*' | awk '{print $NF}' | sort -un | tr '\n' ' ')"
done
"$HERE/run_tl.sh" || fail=1
# faults: layer, kind
python3 "$HERE/export_bin.py" "$CK" "$S/b2_c2_fault" --layer b2.c2 --images 2 --fault lane_row > "$S/b2_c2_fault.export.log"
python3 "$HERE/export_bin.py" "$CK" "$S/b2_c1_fault" --layer b2.c1 --images 2 --fault thr_off > "$S/b2_c1_fault.export.log"
for spec in "lane_row $S/b2_c2_fault" "thr_off $S/b2_c1_fault" "res $S/b2_c2" "merge_drop $S/b2_c2" "phase $S/b2_c1" "thr_inv $S/b2_c1" "bits_addr $S/b2_c1"; do
    set -- $spec
    m=$1; d=$2
    if [ "$m" = lane_row ] || [ "$m" = thr_off ]; then mut=""; else mut=$m; fi
    if "$HERE/run_bin.sh" "$d" $mut > "$d/mut_$m.log" 2>&1; then echo "FAULT $m PASSED: the bench does not see it"; fail=1
    elif grep -q 'did not change the RTL' "$d/mut_$m.log"; then echo "MUTANT $m VACUOUS: it does not change the RTL"; fail=1
    else echo "FAIL (expected) fault $m on $(basename "$d"): $(grep -E 'BIN_TB (npe|PASS|FAIL|watchdog)' "$d/mut_$m.log" | cut -c1-110 | head -2 | tr '\n' ' ')"; fi
done
exit $fail
