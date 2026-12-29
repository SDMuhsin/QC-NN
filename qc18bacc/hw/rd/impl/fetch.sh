#!/bin/bash
# Mirrors a run's status, VERSION, run.cfg, logs, markers and reports to $QB_CHIP_LOCAL/<run>/ (default /tmp/qcnn_scratch/chip/<run>/),
# plus the routed checkpoint (postroute.dcp) when the run's verdict is PASS or -d is given.
#   fetch.sh NN RUN [-d]
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/tau.sh"
H=$1 R=$2 DCP=${3:-}
D=$TAU_ROOT/$R
L=$LOCAL_ROOT/$R
mkdir -p "$L"
tget "$H" "$D/" "$L/" --include='status.txt' --include='VERSION' --include='run.cfg' --include='runner.log' --include='viv_a*.log' \
    --include='done/***' --include='rpt/***' --exclude='*'
if grep -qx "verdict PASS" "$L/status.txt" || [ "$DCP" = -d ]; then
    if [ -f "$L/done/postroute" ]; then TAU_TIMEOUT=3600 tget "$H" "$D/postroute.dcp" "$L/"; fi
fi
grep -E "^(step|state|verdict|wns|whs|unrouted|route_errors|w35_447|hardblock_warn|clb_pct|lut|b36|dsp|updated) " "$L/status.txt" | tr '\n' ' '
echo
ls "$L/rpt" | wc -l
