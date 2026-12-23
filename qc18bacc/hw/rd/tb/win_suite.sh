#!/usr/bin/env bash
# Window former suite on real E6 data: every conv pass of the network (3 x 3 stride 1 / 2, 1x1 stride 2, int8 block 6) with the PE count of the
# rdpipe plan at T = 3628, full-speed input; then the seeded faults (pad, row, phase) on b2.c1 (3 x 3 stride 2) and b6.c1 (int8), which must FAIL.
#   CUDA_VISIBLE_DEVICES=0 qc18bacc/hw/rd/tb/win_suite.sh RUN/best.pt <scratch dir>        exit status 0 = every nominal run PASS and every mutant FAIL
# Environment: LPE_PLUSARGS (e.g. "+inpix=3": paced input), QB_TB_WORK.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
CK=$1; S=$2
mkdir -p "$S"
fail=0
# layer, PE count, images
for spec in "b0.c1 6 2" "b0.c2 6 2" "b1.c1 6 2" "b1.c2 6 2" "b2.c1 3 4" "b2.sc 2 4" "b2.c2 5 4" "b3.c1 5 4" "b3.c2 5 4" "b4.c1 3 6" "b4.sc 1 6" \
            "b4.c2 5 6" "b5.c1 5 6" "b5.c2 5 6" "b6.c1 12 8" "b6.sc 2 8" "b6.c2 25 8" "b7.c1 5 8" "b7.c2 5 8"; do
    set -- $spec
    d=$S/${1//./_}
    python3 "$HERE/export_win.py" "$CK" "$d" --layer "$1" --npe "$2" --images "$3" > /dev/null
    if "$HERE/run_win.sh" "$d" > "$d/run.log" 2>&1; then echo "PASS $1 (npe $2, images $3): $(grep WIN_TB "$d/run.log" | cut -c1-110)"
    else echo "FAIL $1"; fail=1; fi
done
for l in b2.c1 b6.c1; do
    for m in pad row phase; do
        if "$HERE/run_win.sh" "$S/${l//./_}" "$m" > "$S/${l//./_}/mut_$m.log" 2>&1; then echo "MUTANT $m on $l PASSED: the bench does not see it"; fail=1
        else echo "FAIL (expected) mutant $m on $l: $(grep -E 'WIN_TB' "$S/${l//./_}/mut_$m.log" | cut -c1-90)"; fi
    done
done
exit $fail
