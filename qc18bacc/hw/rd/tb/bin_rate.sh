#!/usr/bin/env bash
# Image interval of the binary layer engines at chosen PE counts on a range of test images, for the calibration / validation of compile/binrate.py:
#   qc18bacc/hw/rd/tb/bin_rate.sh <best.pt> <scratch dir> <first-last> <layer>:<npe> [<layer>:<npe> ...]     (npe 0 = rdpipe's PE count at T 3,628)
# Per spec: export_bin.py (real test images first..last of the split, all earlier passes by dataflow.do_pass) + run_bin.sh (Verilator, full-tensor compare), the vectors and
# the bench log in <scratch dir>/<layer>_n<npe>_<first>-<last>.  Evaluate with:  python3 qc18bacc/hw/rd/tb/bin_rate.py <best.pt> --report <scratch dir>/*_n*_*-*
# The specs of a run: python3 qc18bacc/hw/rd/tb/bin_rate.py <best.pt> --picks.  Environment: QB_TB_WORK, as run_bin.sh.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
CK=$1; S=$2; R=$3; shift 3
mkdir -p "$S"
for spec in "$@"; do
    l=${spec%%:*}; n=${spec##*:}
    d=$S/${l//./_}_n${n}_$R
    npe=""; [ "$n" != 0 ] && npe="--npe $n"
    python3 "$HERE/export_bin.py" "$CK" "$d" --layer "$l" $npe --images-idx "$(seq -s, "${R%-*}" "${R#*-}")" > "$d.export.log" 2>&1 || { echo "EXPORT FAIL $spec"; tail -2 "$d.export.log"; continue; }
    "$HERE/run_bin.sh" "$d" > "$d/run.log" 2>&1
    echo "$spec: $(grep -o 'mismatches [0-9]*' "$d/run.log" | head -1), image intervals $(grep '^IMG' "$d/run.log" | grep -o 'interval to image [0-9]*: [0-9]*' | awk '{print $NF}' | sort -un | tr '\n' ' ')"
done
