#!/usr/bin/env bash
# qc18bacc FPGA track, single entry (Vivado non-project flow flow.tcl, out of context, top qb_chip):
#   qc18bacc/fpga/run.sh synth <dir> <part> [period]   synth_design of qb_chip.f on <part> -> <dir>/synth.dcp, rpt/synth_*
#   qc18bacc/fpga/run.sh impl  <dir> <period>          opt / place / phys_opt / route / phys_opt of <dir>/synth.dcp -> route.dcp, rpt/route_*
#   qc18bacc/fpga/run.sh srcs  <dir>                   only the resolved defines / sources (<dir>/srcs.tcl)
#   qc18bacc/fpga/run.sh rtlsim <dir> <prog> <img>...   reference: image-to-logits bench hw/tb/run_tb_chip.sh (Verilator) on
#                                                      the RTL of qb_chip.f -> <dir>/qb_chip_fpga_rtl, logits_rtl_fpga_rtl.txt
#   qc18bacc/fpga/run.sh sim   <dir> <prog> <img>...   the same bench (gate-level mode QBT_GLS) on the functional simulation
#                                                      netlist of <dir>/synth.dcp (UNISIM) -> <dir>/<sim>, logits_rtl_fpga_net.txt
# period in ns (synth default 10); port path budget QB_FPGA_IO x period (default 0.5, clk.xdc).  Vivado:
# QB_VIVADO_SETTINGS (settings64.sh, sourced when vivado is not on PATH); threads QB_FPGA_JOBS (default 8).  sim:
# QB_FPGA_SIM vcs (default; VCS of QB_VCS_HOME, else PATH; extra options QB_FPGA_VCS) | xsim (extra xelab QB_FPGA_XELAB).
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
    vivado_env
    cd "$1" && QB_FPGA_STEP=$2 QB_FPGA_XDC=$HERE/clk.xdc QB_FPGA_JOBS=${QB_FPGA_JOBS:-8} QB_FPGA_IO=${QB_FPGA_IO:-0.5} \
        vivado -mode batch -nojournal -log "$2.log" -source "$HERE/flow.tcl" < /dev/null > /dev/null 2>&1
    grep -h '^QB_FPGA_' "$2.log"; grep -q "^QB_FPGA_DONE $2" "$2.log"
}
TB=$HERE/../hw/tb
vivado_env() { command -v vivado > /dev/null || { set +u; . "${QB_VIVADO_SETTINGS:?vivado not on PATH and no QB_VIVADO_SETTINGS}"; set -u; }; }
# vcs_env: QB_VCS_HOME first on PATH when set (another tool named vcs may already be on PATH)
vcs_env() { [ -z "${QB_VCS_HOME:-}" ] || { export VCS_HOME=$QB_VCS_HOME; PATH=$VCS_HOME/bin:$PATH; }; vcs -ID > /dev/null 2>&1 || { echo "QB_FPGA_FAIL: no Synopsys vcs (QB_VCS_HOME)"; return 1; }; }
defs() { sed -n 's/^set QB_DEFS {\(.*\)}$/\1/p' "$1/srcs.tcl"; }
# rtlsim <dir> <prog> <img>...: the shared bench script builds the hw/rtl sources itself (its list must be the hw/rtl part
# of srcs.tcl: checked), the FPGA memories are added as extra Verilator sources, the defines are those of srcs.tcl
rtlsim() {
    local d=$1 s x=() nr; shift
    srcs "$d" || return 1
    for s in $(sed -n 's/^set QB_SRCS {\(.*\)}$/\1/p' "$d/srcs.tcl"); do
        case $s in
        */hw/rtl/*) grep -q "\"\$RTL/$(basename "$s")\"" "$TB/run_tb_chip.sh" || { echo "QB_FPGA_FAIL: run_tb_chip.sh does not build $s"; return 1; } ;;
        *)          x+=("$s") ;;
        esac
    done
    nr=$(grep -o '"\$RTL/[A-Za-z0-9_]*\.sv"' "$TB/run_tb_chip.sh" | sort -u | wc -l)
    [ "$nr" = "$(grep -o '/hw/rtl/[A-Za-z0-9_]*\.sv' "$d/srcs.tcl" | sort -u | wc -l)" ] || { echo "QB_FPGA_FAIL: run_tb_chip.sh builds $nr hw/rtl sources, srcs.tcl names others"; return 1; }
    export QB_TB_WORK=$d QBT_TAG=_fpga_rtl
    QBT_DEFS="+define+$(defs "$d" | xargs | tr ' ' '+')" QBT_VFLAGS="${x[*]}" "$TB/run_tb_chip.sh" build || return 1
    "$TB/run_tb_chip.sh" run "$@"
    grep -q '^QB_CHIP_TB .* PASS$' "$1/../sim_chip_fpga_rtl.log"
}
# sim <dir> <prog> <img>...: netlist step (when synth.dcp is newer than the netlist), then the bench in its gate-level mode
# (QBT_GLS: ports only, no internal taps) on netlist + glbl + the UNISIM models of the Vivado install, simulator
# QB_FPGA_SIM (vcs: default; xsim) in <dir>/<simulator>.  The bench has no timescale; it gets 1 us (clock period 10 us),
# so glbl's power-on GSR (100 ns, register INIT values) ends long before its first edge / host write (at 5 us / 30 us;
# with 1 ns the GSR would swallow the first writes).  Functional: no specify paths / timing checks.
# QB_FPGA_SAIF=<file> (vcs, >= 3 images): SAIF of the DUT instance (names of the netlist's qb_chip) over the inference
# window of image 1, [go of image 1, go of image 2), via the bench's QBT_VSAIF hook (QB_CHIP_VSAIF line in sim.log).
sim() {
    local d=$1 p i=0 a=() x s=${QB_FPGA_SIM:-vcs} m=(); shift
    [ $# -ge 2 ] || { echo "QB_FPGA_FAIL: sim <dir> <prog> <img>..."; return 1; }
    if [ -n "${QB_FPGA_SAIF:-}" ] && { [ "$s" != vcs ] || [ $# -lt 4 ]; }; then echo "QB_FPGA_FAIL: QB_FPGA_SAIF needs vcs and 3 images"; return 1; fi
    for x in "$@"; do x=$(realpath -e "$x") || return 1; m+=("$x"); done     # the simulator runs in <dir>/<sim>
    p=${m[0]}; set -- "${m[@]:1}"
    [ -f "$d/synth.dcp" ] || { echo "QB_FPGA_FAIL: no $d/synth.dcp"; return 1; }
    [ -f "$d/srcs.tcl" ] || srcs "$d" || return 1
    if [ ! "$d/qb_chip_funcsim.v" -nt "$d/synth.dcp" ]; then vivado_run "$d" netlist || return 1; fi
    vivado_env
    mkdir -p "$d/$s" && cd "$d/$s" || return 1
    case $s in
    vcs)  vcs_env || return 1
          for x in $(defs "$d") QBT_GLS ${QB_FPGA_SAIF:+QBT_VSAIF}; do a+=("+define+$x"); done
          vcs -full64 -sverilog -timescale=1us/1ps "${a[@]}" "$TB/tb_qb_chip.sv" "$d/qb_chip_funcsim.v" \
              "$XILINX_VIVADO/data/verilog/src/glbl.v" -y "$XILINX_VIVADO/data/verilog/src/unisims" +libext+.v \
              -top tb_qb_chip -top glbl +nospecify +notimingcheck -j"${QB_FPGA_JOBS:-8}" ${QB_FPGA_VCS:-} -o simv -l vcs.log \
              > /dev/null 2>&1 || { grep -m 20 -A 3 'Error-' vcs.log; return 1; }
          a=(); for x in "$@"; do a+=("+dir$i=$x"); i=$((i + 1)); done
          [ -z "${QB_FPGA_SAIF:-}" ] || a+=("+vsaif=$QB_FPGA_SAIF")
          ./simv +prog="$p" +n=$i +tag=_fpga_net "${a[@]}" -l sim.log > /dev/null 2>&1 ;;
    xsim) for x in $(defs "$d") QBT_GLS; do a+=(-d "$x"); done
          xvlog -sv "${a[@]}" "$TB/tb_qb_chip.sv" > xvlog_tb.log 2>&1 || { grep -m 20 ERROR xvlog_tb.log; return 1; }
          xvlog "$d/qb_chip_funcsim.v" "$XILINX_VIVADO/data/verilog/src/glbl.v" > xvlog_net.log 2>&1 || { grep -m 20 ERROR xvlog_net.log; return 1; }
          xelab -L unisims_ver -relax ${QB_FPGA_XELAB:--mt off} --timescale 1us/1ps -s qb_chip_net tb_qb_chip glbl > xelab.log 2>&1 || { grep -m 20 ERROR xelab.log; return 1; }
          a=(); for x in "$@"; do a+=(-testplusarg "dir$i=$x"); i=$((i + 1)); done
          xsim qb_chip_net -R -testplusarg "prog=$p" -testplusarg "n=$i" -testplusarg tag=_fpga_net "${a[@]}" > sim.log 2>&1 ;;
    *)    echo "QB_FPGA_FAIL: QB_FPGA_SIM=$s (vcs | xsim)"; return 1 ;;
    esac
    grep -E 'QB_CHIP|MISMATCH|ERROR|Error|Fatal' sim.log | head -60
    grep -q '^QB_CHIP_TB GLS .* PASS$' sim.log
}
step=${1:-}; dir=${2:-}
[ -n "$dir" ] && mkdir -p "$dir" && dir=$(cd "$dir" && pwd) || { sed -n '2,13p' "$0"; exit 1; }
case $step in
srcs)  srcs "$dir" ;;
synth) srcs "$dir" && QB_FPGA_PART=${3:?part} QB_FPGA_PERIOD=${4:-10} vivado_run "$dir" synth ;;
impl)  QB_FPGA_PERIOD=${3:?period} vivado_run "$dir" impl ;;
rtlsim) shift 2; rtlsim "$dir" "$@" ;;
sim)   shift 2; sim "$dir" "$@" ;;
*)     sed -n '2,13p' "$0"; exit 1 ;;
esac || { echo "QB_FPGA_FAIL $step $dir"; exit 1; }
