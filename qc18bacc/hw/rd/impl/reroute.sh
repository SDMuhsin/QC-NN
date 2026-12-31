#!/bin/bash
# Reroute run from an existing routed run on the same build host (legalises a postroute.dcp with nets that have routing conflicts):
#   reroute.sh -c COMMIT -r NEWRUN -H NN:STRATEGY -s SRCRUN [-F FOCUS] [-S SAIF:STRIP] [-g ..] [-o ..] [-X STEP] [-T TRIES] [-y]
# = launch.sh -D $TAU_ROOT/SRCRUN/postroute.dcp -E: new run dir TAU_ROOT/NEWRUN (VERSION: commit + source dcp); flow.tcl step postroute in
# reroute mode (incremental route_design, the strategy's post-route phys_opt_design when WNS < 0, a final route_design when routing is still
# illegal) -> postroute.dcp (fetch.sh, saif_launch.sh -d, reroute.sh -s take it), then the standard reports, power and status.txt.
# STRATEGY = the source run's (its route / post-route options; VERSION also records the source run's VERSION line).  Resume: launch.sh -R -r NEWRUN -H NN.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/site.cfg"
SRC= ARGS=()
while [ $# -gt 0 ]; do
    if [ "$1" = -s ]; then SRC=${2:-}; shift $(($# > 1 ? 2 : 1)); else ARGS+=("$1"); shift; fi
done
[ -n "$SRC" ] || { sed -n 2,7p "$0"; exit 2; }
case $SRC in */*|*..*) echo "-s $SRC: give a run name under TAU_ROOT (no / or ..)"; exit 2 ;; esac
exec bash "$HERE/launch.sh" "${ARGS[@]}" -D "$TAU_ROOT/$SRC/postroute.dcp" -E
