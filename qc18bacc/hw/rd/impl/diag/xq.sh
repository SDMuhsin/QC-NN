#!/bin/sh
# xq.sh <postroute.dcp> <out_dir> <tag> : run xq.tcl (read-only DCP queries) in Vivado batch; log in <out_dir>/xq_<tag>.log
D=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$2"
cd "$2" && vivado -mode batch -nojournal -log "xq_$3.log" -source "$D/xq.tcl" -tclargs "$1" "$2" "$3"
