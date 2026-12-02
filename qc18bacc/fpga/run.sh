#!/usr/bin/env bash
# qc18bacc FPGA track, single entry (Vivado non-project flow flow.tcl, out of context, top qb_chip):
#   qc18bacc/fpga/run.sh synth <dir> <part> [period]   synth_design of qb_chip.f on <part> -> <dir>/synth.dcp, rpt/synth_*
#   qc18bacc/fpga/run.sh impl  <dir> <period>          opt / place / phys_opt / route / phys_opt of <dir>/synth.dcp -> route.dcp, rpt/route_*
#   qc18bacc/fpga/run.sh srcs  <dir>                   only the resolved defines / sources (<dir>/srcs.tcl)
# period in ns (synth default 10); port path budget QB_FPGA_IO x period (default 0.5, clk.xdc).  Vivado:
# QB_VIVADO_SETTINGS (settings64.sh, sourced when vivado is not on PATH); threads QB_FPGA_JOBS (default 8).
# Log <dir>/<step>.log; exit non-zero without QB_FPGA_DONE.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
# The chip defines of the ASIC chip build (asic/flow/synth/run.sh: R10W, then QB_TOP_PTR=1), read from that script
R10W=$(sed -n "s/^R10W='\(.*\)'\$/\1/p" "$HERE/../asic/flow/synth/run.sh")
[ -n "$R10W" ] || { echo "QB_FPGA_FAIL: no R10W in asic/flow/synth/run.sh"; exit 1; }

# flist <file list>: D <define> / S <source> / X <basename> lines (syntax: qb_chip.f header)
flist() {
    local d a b; d=$(cd "$(dirname "$1")" && pwd)
    sed 's#//.*##' "$1" | while read -r a b; do
        case $a in
        '')        ;;
        +define+*) tr '+' '\n' <<< "${a#+define+}" | sed '/^$/d; s/^/D /' ;;
        -f)        flist "$d/$b" || return 1 ;;
        -x)        echo "X $b" ;;
        *)         [ -f "$d/$a" ] || { echo "QB_FPGA_FAIL: missing source $d/$a" >&2; return 1; }; echo "S $(realpath "$d/$a")" ;;
        esac
    done
}
# srcs <dir>: <dir>/srcs.tcl (QB_DEFS, QB_SRCS) of qb_chip.f + the chip defines
srcs() {
    local l; l=$(flist "$HERE/qb_chip.f") || return 1
    l+=$'\n'$(tr '+' '\n' <<< "${R10W#+define+}+QB_TOP_PTR=1" | sed '/^$/d; s/^/D /')
    { printf 'set QB_DEFS {%s}\n' "$(awk '$1 == "D" { printf " %s", $2 }' <<< "$l")"
      printf 'set QB_SRCS {%s}\n' "$(awk '$1 == "X" { x[$2] = 1 } $1 == "S" { s[++n] = $2 }
          END { for (i = 1; i <= n; i++) { b = s[i]; sub(/.*\//, "", b); if (!(b in x)) printf " %s", s[i] } }' <<< "$l")"
    } > "$1/srcs.tcl"
}
vivado_run() {   # vivado_run <dir> <step>
    command -v vivado > /dev/null || { set +u; . "${QB_VIVADO_SETTINGS:?vivado not on PATH and no QB_VIVADO_SETTINGS}"; set -u; }
    cd "$1" && QB_FPGA_STEP=$2 QB_FPGA_XDC=$HERE/clk.xdc QB_FPGA_JOBS=${QB_FPGA_JOBS:-8} QB_FPGA_IO=${QB_FPGA_IO:-0.5} \
        vivado -mode batch -nojournal -log "$2.log" -source "$HERE/flow.tcl" < /dev/null > /dev/null 2>&1
    grep -h '^QB_FPGA_' "$2.log"; grep -q "^QB_FPGA_DONE $2" "$2.log"
}
step=${1:-}; dir=${2:-}
[ -n "$dir" ] && mkdir -p "$dir" && dir=$(cd "$dir" && pwd) || { sed -n '2,7p' "$0"; exit 1; }
case $step in
srcs)  srcs "$dir" ;;
synth) srcs "$dir" && QB_FPGA_PART=${3:?part} QB_FPGA_PERIOD=${4:-10} vivado_run "$dir" synth ;;
impl)  QB_FPGA_PERIOD=${3:?period} vivado_run "$dir" impl ;;
*)     sed -n '2,7p' "$0"; exit 1 ;;
esac || { echo "QB_FPGA_FAIL $step $dir"; exit 1; }
