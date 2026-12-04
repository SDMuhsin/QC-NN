#!/usr/bin/env bash
# qc18bacc FPGA track, single entry (Vivado non-project flow flow.tcl, out of context, top qb_chip):
#   qc18bacc/fpga/run.sh synth <dir> <part> [period]   synth_design of qb_chip.f on <part> -> <dir>/synth.dcp, rpt/synth_*,
#                                                      synth.dcp.src (md5 of synth.dcp and of the sources: srcs.tcl + the content of
#                                                      every file it names; impl / sim / power / rtlsim refuse sources other than those of
#                                                      the tree of the run.sh being run: its srcs.tcl is regenerated in <dir>/.now)
#                                                      (the stale outputs of the later steps of <dir>, sim / rtlsim included, are deleted)
#   qc18bacc/fpga/run.sh impl  <dir> <period>          opt / place / phys_opt / route / phys_opt of <dir>/synth.dcp -> route.dcp,
#                                                      rpt/route_*; QB_FPGA_IMPL_PASS | QB_FPGA_IMPL_FAIL <reasons> (impl_gate);
#                                                      refused unless <dir>/synth.dcp is a synth of the sources of this tree;
#                                                      deletes power.log, rpt/power_*, power.saif; on PASS only route.dcp.src (md5 of the synth.dcp read and of route.dcp)
#   qc18bacc/fpga/run.sh power <dir> <dcp> <period> [saif]  report_power of <dcp> (a fully routed route.dcp of impl with
#                                                      its .src: dcp_ok; clock <period>): vectorless,
#                                                      + SAIF-annotated with <saif> (of a PASS sim of the synth.dcp next
#                                                      to <dcp>: <saif>.ok; -> <dir>/power.saif, saif_prep) -> rpt/power_*;
#                                                      a SAIF run needs confidence High and >= 90 % of the design nets matched
#   qc18bacc/fpga/run.sh srcs  <dir>                   only the resolved defines / sources (<dir>/srcs.tcl)
#   qc18bacc/fpga/run.sh rtlsim <dir> <prog> <img>...   reference: image-to-logits bench hw/tb/run_tb_chip.sh (Verilator) on
#                                                      the RTL of qb_chip.f (<dir>/rtlsim/srcs.tcl of the current tree; refused when
#                                                      <dir> holds a synth.dcp of other sources), >= 1 image
#                                                      -> <dir>/qb_chip_fpga_rtl, <dir>/rtlsim/{sim_chip_fpga_rtl.log, logits_img<i>_fpga_rtl.txt}
#   qc18bacc/fpga/run.sh sim   <dir> <prog> <img>...   the same bench (gate-level mode QBT_GLS) on the functional simulation
#                                                      netlist of <dir>/synth.dcp (UNISIM; defines of the srcs.tcl synth read)
#                                                      -> <dir>/<sim>/{sim.log, logits_img<i>_fpga_net.txt}
# period in ns (synth default 10); port path budget QB_FPGA_IO x period (default 0.5, clk.xdc).  SAIF: the DUT
# instance path QB_FPGA_SAIF_STRIP (default tb_qb_chip/dut, the instance of hw/tb/tb_qb_chip.sv).  Vivado:
# QB_VIVADO_SETTINGS (settings64.sh, sourced when vivado is not on PATH); threads QB_FPGA_JOBS (default 8).  sim:
# QB_FPGA_SIM vcs (default; VCS of QB_VCS_HOME, else PATH; extra options QB_FPGA_VCS) | xsim (extra xelab QB_FPGA_XELAB).
# Log <dir>/<step>.log (deleted first); exit non-zero unless Vivado exits 0 with QB_FPGA_DONE.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
# The chip defines of the ASIC chip build (asic/flow/synth/run.sh: R10W, then QB_TOP_PTR=1), read from that script
R10W=$(sed -n "s/^R10W='\(.*\)'\$/\1/p" "$HERE/../asic/flow/synth/run.sh")
[ -n "$R10W" ] || { echo "QB_FPGA_FAIL: no R10W in asic/flow/synth/run.sh"; exit 1; }

# flist <file list>: D <define> / S <source> / X <basename> lines (syntax: qb_chip.f header)
flist() {
    local d a b
    [ -f "$1" ] || { echo "QB_FPGA_FAIL: missing file list $1" >&2; return 1; }
    d=$(cd "$(dirname "$1")" && pwd)
    sed 's#//.*##' "$1" | while read -r a b || [ -n "$a" ]; do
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
# srcs_files <srcs.tcl>: the source files it names; srcs_hash <srcs.tcl>: md5 of its text (paths, defines) and of the content of
# every source file (the provenance of synth.dcp: synth.dcp.src, checked by synth_ok)
srcs_files() { sed -n 's/^set QB_SRCS {\(.*\)}$/\1/p' "$1"; }
srcs_hash() { local f; { cat "$1"; for f in $(srcs_files "$1"); do md5sum "$f"; done; } | md5sum | cut -c1-32; }
# srcs_now <dir>: <dir>/.now/srcs.tcl = the sources of THIS tree (the run.sh being run), never the <dir>/srcs.tcl that synth
# read (possibly another tree's); synth_ok_now <dir>: <dir>/synth.dcp is the output of a passed synth of exactly these
srcs_now() { mkdir -p "$1/.now" && srcs "$1/.now"; }
synth_ok_now() { srcs_now "$1" && synth_ok "$1" "$1/.now/srcs.tcl"; }
# saif_prep <saif> <strip> <period> <out>: the SAIF of a zero-delay bench run as Vivado reads it, -> <out>
#  - <strip> (a/b/..) must be the SAIF's outer INSTANCE nesting (the DUT instance; read_saif -strip_path)
#  - time base: read_saif takes toggle rates as TC / DURATION in absolute time and the clock from create_clock
#    (Power 33-334 when they differ); the bench clock period (2 DURATION / TC of the DUT net clk, x TIMESCALE; 10 us
#    with the 1 us time unit of sim) is not the implementation period, so the durations T0 / T1 / TX / TZ / TB /
#    DURATION are scaled by <period> / bench period: a unit conversion (the per-cycle activity of a zero-delay run does
#    not depend on the period; TC / IG are counts, unscaled).  The bench period must be a whole number of TIMESCALE
#    units, and every net's T0 + T1 + TX + TZ must equal DURATION after scaling (within the rounding of its terms)
#  - <out> is written to a temporary file next to it and moved into place on a pass; <out> must not be <saif>.  The
#    SAIF's parentheses must balance (escaped \( \) excluded) and its last one must close the top-level form
#  - no "(null)" names: Vivado names unnamed scopes so in the netlist and VCS writes them escaped (\(null\)), a syntax
#    error of read_saif (Power 33-52); the RTL labels every block with declarations, a remaining one fails here
saif_prep() {
    local top ts tsu d tc f t
    [ "$(realpath -m "$1")" != "$(realpath -m "$4")" ] || { echo "QB_FPGA_FAIL: saif_prep input and output are the same file $1"; return 1; }
    read -r top ts tsu d tc < <(head -c 65536 "$1" | awk '
        /\(TIMESCALE / { gsub(/[()"]/, ""); ts = $2 " " $3 } /\(DURATION / { gsub(/[()]/, ""); d = $2 }
        /\(INSTANCE / { sub(/.*\(INSTANCE +/, ""); p = p (p == "" ? "" : "/") $1; next }
        /\((NET|PORT|CELL)/ { n = 1 } n && /^ *\(clk$/ { c = 1 } c && /\(TC / { gsub(/[()]/, " "); tc = $2; exit }
        END { print p, ts, d, tc }')
    [ "$top" = "$2" ] || { echo "QB_FPGA_FAIL: SAIF $1 instance nesting '$top', strip path '$2'"; return 1; }
    f=$(awk -v ts="$ts" -v u="$tsu" -v d="$d" -v tc="$tc" -v p="$3" 'BEGIN {
        split("s 1e9 ms 1e6 us 1e3 ns 1 ps 1e-3 fs 1e-6", m, " "); for (i = 1; i < 12; i += 2) ns[m[i]] = m[i + 1]
        if (!(u in ns) || d <= 0 || tc <= 0) exit 1; bu = 2 * d / tc; bp = bu * ts * ns[u]
        if (bu != int(bu)) { printf "QB_FPGA_FAIL: SAIF bench clock period 2 DURATION / TC = 2 x %s / %s, not a whole number of TIMESCALE units %s %s\n", d, tc, ts, u; exit 2 }
        printf "%s %s %.17g\n", bu, bp, p / bp }'); case $? in 0) ;; 2) echo "$f"; return 1 ;;
        *) echo "QB_FPGA_FAIL: SAIF $1 without TIMESCALE / DURATION / DUT clk toggle count"; return 1 ;; esac
    t=$(mktemp "$(dirname "$4")/.saif_prep.XXXXXX") || return 1
    awk -v bu="${f%% *}" -v bp="$(cut -d' ' -f2 <<< "$f")" -v f="${f##* }" -v ts="$ts $tsu" -v src="$1" -v out="$t" '
        function sc(s,  r, k, a, v) {                    # s with its (T0|T1|TX|TZ|TB|DURATION n) values scaled by f
            r = ""
            while (match(s, /\((T0|T1|TX|TZ|TB|DURATION) [0-9.]+\)/)) {
                k = substr(s, RSTART + 1, RLENGTH - 2); split(k, a, " "); v = sprintf("%.0f", a[2] * f)
                if (a[1] == "DURATION") { if (D == "") D = v } else if (a[1] != "TB") { if (a[1] == "T0") { chk(); l0 = NR } sum += v; nt++ }
                r = r substr(s, 1, RSTART - 1) "(" a[1] " " v ")"; s = substr(s, RSTART + RLENGTH)
            }
            return r s }
        function chk() {                                 # the net before: T0 + T1 + TX + TZ = DURATION (scaled)
            if (nt && (sum - D > (nt + 1) / 2 || D - sum > (nt + 1) / 2)) { if (!bad++) bn = l0 ": " sum " != " D }
            if (nt) nn0++; sum = nt = 0 }
        function par(s,  i, c, t) {                      # depth dp of the unescaped parentheses; top: the top-level form closed
            t = top; if (t && s ~ /[^ \t\r]/) { if (!pb) pb = NR ": text after the top-level close" }
            gsub(/\\[()]/, "", s); gsub(/[^()]/, "", s)
            for (i = 1; i <= length(s); i++) {
                c = substr(s, i, 1); dp += c == "(" ? 1 : -1
                if (top || dp < 0) { if (!pb) pb = NR ": unbalanced" } else if (dp == 0) top = 1 }
            if (top && !t && $0 !~ /(^|[^\\])\)[ \t\r]*$/) { if (!pb) pb = NR ": text after the top-level close" }
        }
        /\(null\\?\)/ { nn++ }
        { par($0); print sc($0) > out }
        END { chk()
              if (pb || !top) { printf "QB_FPGA_FAIL: SAIF %s: parentheses do not balance to one top-level form (%s)\n", src, pb ? "line " pb : "depth " dp " at the end: truncated"; exit 1 }
              if (nn) { printf "QB_FPGA_FAIL: SAIF %s: %d lines with (null)-named entries (unnamed RTL scopes)\n", src, nn; exit 1 }
              if (bad || !nn0) { printf "QB_FPGA_FAIL: SAIF %s: %d of %d nets with scaled T0 + T1 + TX + TZ != DURATION (first: the net at line %s)\n", src, bad, nn0, bn; exit 1 }
              printf "QB_FPGA_SAIF bench clock period %s x %s = %s ns, time scale %s, %d nets T0 + T1 + TX + TZ = DURATION, 0 (null) names, balanced\n", bu, ts, bp, f, nn0 }' "$1" &&
        mv -f "$t" "$4" || { rm -f "$t" "$4"; return 1; }
}
# vivado_run <dir> <step> [<gate>]: the step's log and primary outputs are deleted first; pass = Vivado exit status 0 and
# QB_FPGA_DONE <step> in the log of this run, and <gate> (a function of the log) passing: a failing gate prints the QB_FPGA lines
# without the DONE line, then its reason
vivado_run() {
    local rc o why; case $2 in
        synth)   o='synth.dcp synth.dcp.src rpt/synth_* place.dcp route.dcp route.dcp.src impl.log rpt/route_* power.log rpt/power_* power.saif
                    qb_chip_funcsim.v qb_chip_funcsim.v.src rtlsim/sim_chip_fpga_rtl.log rtlsim/logits_img*_fpga_rtl.txt'
                 rm -rf "$1/vcs" "$1/xsim" || return 1 ;;
        impl)    o='place.dcp route.dcp route.dcp.src rpt/route_* power.log rpt/power_* power.saif' ;;
        netlist) o='qb_chip_funcsim.v qb_chip_funcsim.v.src' ;;
        power)   o='rpt/power_*' ;; esac
    vivado_env
    cd "$1" && rm -f "$2.log" ${o:-} || return 1
    QB_FPGA_STEP=$2 QB_FPGA_XDC=$HERE/clk.xdc QB_FPGA_JOBS=${QB_FPGA_JOBS:-8} QB_FPGA_IO=${QB_FPGA_IO:-0.5} \
        vivado -mode batch -nojournal -log "$2.log" -source "$HERE/flow.tcl" < /dev/null > /dev/null 2>&1; rc=$?
    if [ $rc = 0 ] && [ -n "${3:-}" ]; then
        why=$("$3" "$2.log") || { grep -h '^QB_FPGA_' "$2.log" | grep -v "^QB_FPGA_DONE $2"; echo "QB_FPGA_FAIL: $why"; return 1; }
    fi
    [ -f "$2.log" ] && grep -h '^QB_FPGA_' "$2.log"
    [ $rc = 0 ] || { echo "QB_FPGA_FAIL: vivado $2 exit status $rc"; return 1; }
    grep -q "^QB_FPGA_DONE $2" "$2.log"
}
TB=$HERE/../hw/tb
vivado_env() { command -v vivado > /dev/null || { set +u; . "${QB_VIVADO_SETTINGS:?vivado not on PATH and no QB_VIVADO_SETTINGS}"; set -u; }; }
# vcs_env: QB_VCS_HOME first on PATH when set (another tool named vcs may already be on PATH)
vcs_env() { [ -z "${QB_VCS_HOME:-}" ] || { export VCS_HOME=$QB_VCS_HOME; PATH=$VCS_HOME/bin:$PATH; }; vcs -ID > /dev/null 2>&1 || { echo "QB_FPGA_FAIL: no Synopsys vcs (QB_VCS_HOME)"; return 1; }; }
defs() { sed -n 's/^set QB_DEFS {\(.*\)}$/\1/p' "$1/srcs.tcl"; }
# rtlsim <dir> <prog> <img>... (>= 1): the shared bench script builds the hw/rtl sources itself (its list must be the hw/rtl part
# of srcs.tcl: checked), the FPGA memories are added as extra Verilator sources, the defines are those of srcs.tcl.
# Its srcs.tcl is <dir>/rtlsim/srcs.tcl of the current tree (<dir>/srcs.tcl belongs to synth.dcp: synth.dcp.src; when <dir> has
# a synth.dcp or a synth.dcp.src, synth_ok: its sources must be these, a synth.dcp without synth.dcp.src is refused).  All outputs (log, logits) are in <dir>/rtlsim; pass = the bench's exit status 0 and its
# PASS line for this many images in that log
rtlsim() {
    local d=$1 r=$1/rtlsim s x=() nr; shift
    [ $# -ge 2 ] || { echo "QB_FPGA_FAIL: rtlsim <dir> <prog> <img>... (at least one image)"; return 1; }
    mkdir -p "$r" && srcs "$r" || return 1
    { [ ! -e "$d/synth.dcp" ] && [ ! -e "$d/synth.dcp.src" ]; } || synth_ok "$d" "$r/srcs.tcl" || return 1
    for s in $(srcs_files "$r/srcs.tcl"); do
        case $s in
        */hw/rtl/*) grep -q "\"\$RTL/$(basename "$s")\"" "$TB/run_tb_chip.sh" || { echo "QB_FPGA_FAIL: run_tb_chip.sh does not build $s"; return 1; } ;;
        *)          x+=("$s") ;;
        esac
    done
    nr=$(grep -o '"\$RTL/[A-Za-z0-9_]*\.sv"' "$TB/run_tb_chip.sh" | sort -u | wc -l)
    [ "$nr" = "$(grep -o '/hw/rtl/[A-Za-z0-9_]*\.sv' "$r/srcs.tcl" | sort -u | wc -l)" ] || { echo "QB_FPGA_FAIL: run_tb_chip.sh builds $nr hw/rtl sources, srcs.tcl names others"; return 1; }
    export QB_TB_WORK=$d QBT_TAG=_fpga_rtl QBT_OUT=$r
    QBT_DEFS="+define+$(defs "$r" | xargs | tr ' ' '+')" QBT_VFLAGS="${x[*]}" "$TB/run_tb_chip.sh" build || return 1
    "$TB/run_tb_chip.sh" run "$@" || return 1
    grep -q "^QB_CHIP_TB images $(($# - 1)) done $(($# - 1)) .* PASS\$" "$r/sim_chip_fpga_rtl.log"
}
# netlist <dir>: the netlist step of <dir>/synth.dcp; on a pass qb_chip_funcsim.v.src gets the md5 of the synth.dcp read
netlist() {
    local m
    m=$(md5sum < "$1/synth.dcp" | cut -c1-32) && vivado_run "$1" netlist || return 1
    [ "$(md5sum < "$1/synth.dcp" | cut -c1-32)" = "$m" ] || { echo "QB_FPGA_FAIL: $1/synth.dcp changed during netlist"; return 1; }
    echo "synth.dcp $m" > "$1/qb_chip_funcsim.v.src"
}
# sim <dir> <prog> <img>...: netlist step (unless qb_chip_funcsim.v.src names the md5 of the current synth.dcp), the
# defines of the sources of this tree (synth_ok_now: synth.dcp, the srcs.tcl of this tree and the source files must be those of
# synth.dcp.src, so the defines are those synth read: <dir>/.now/srcs.tcl), then the bench in its gate-level mode
# (QBT_GLS: ports only, no internal taps) on netlist + glbl + the UNISIM models of the Vivado install, simulator
# QB_FPGA_SIM (vcs: default; xsim) in <dir>/<simulator>.  The bench has no timescale; it gets 1 us (clock period 10 us),
# so glbl's power-on GSR (100 ns, register INIT values) ends long before its first edge / host write (at 5 us / 30 us;
# with 1 ns the GSR would swallow the first writes).  Functional: no specify paths / timing checks.
# QB_FPGA_SAIF=<file> (vcs, >= 3 images): SAIF of the DUT instance (names of the netlist's qb_chip) over the inference
# window of image 1, [go of image 1, go of image 2), via the bench's QBT_VSAIF hook (QB_CHIP_VSAIF line in sim.log).
# It and <file>.ok are deleted first; on a PASS run (simulator exit status 0 and the bench's PASS line) <file>.ok gets
# the PASS line, the md5 of the synth.dcp of the netlist (qb_chip_funcsim.v.src) and of the SAIF (checked by power:
# saif_ok), otherwise no SAIF is left.
sim() {
    local d=$1 p i=0 a=() x s=${QB_FPGA_SIM:-vcs} m=() sv= rc n; shift
    [ $# -ge 2 ] || { echo "QB_FPGA_FAIL: sim <dir> <prog> <img>..."; return 1; }
    if [ -n "${QB_FPGA_SAIF:-}" ] && { [ "$s" != vcs ] || [ $# -lt 4 ]; }; then echo "QB_FPGA_FAIL: QB_FPGA_SAIF needs vcs and 3 images"; return 1; fi
    if [ -n "${QB_FPGA_SAIF:-}" ]; then sv=$(realpath -m "$QB_FPGA_SAIF") && rm -f "$sv" "$sv.ok" || return 1; fi
    for x in "$@"; do x=$(realpath -e "$x") || return 1; m+=("$x"); done     # the simulator runs in <dir>/<sim>
    p=${m[0]}; set -- "${m[@]:1}"
    synth_ok_now "$d" || return 1
    n=$(md5sum < "$d/synth.dcp" | cut -c1-32)
    if [ ! -f "$d/qb_chip_funcsim.v" ] || [ "$(sed -n 's/^synth.dcp //p' "$d/qb_chip_funcsim.v.src" 2> /dev/null)" != "$n" ]; then netlist "$d" || return 1; fi
    n=$(sed -n 's/^synth.dcp //p' "$d/qb_chip_funcsim.v.src")
    vivado_env
    mkdir -p "$d/$s" && cd "$d/$s" && rm -f sim.log || return 1
    case $s in
    vcs)  vcs_env || return 1
          for x in $(defs "$d/.now") QBT_GLS ${QB_FPGA_SAIF:+QBT_VSAIF}; do a+=("+define+$x"); done
          vcs -full64 -sverilog -timescale=1us/1ps "${a[@]}" "$TB/tb_qb_chip.sv" "$d/qb_chip_funcsim.v" \
              "$XILINX_VIVADO/data/verilog/src/glbl.v" -y "$XILINX_VIVADO/data/verilog/src/unisims" +libext+.v \
              -top tb_qb_chip -top glbl +nospecify +notimingcheck -j"${QB_FPGA_JOBS:-8}" ${QB_FPGA_VCS:-} -o simv -l vcs.log \
              > /dev/null 2>&1 || { grep -m 20 -A 3 'Error-' vcs.log; return 1; }
          a=(); for x in "$@"; do a+=("+dir$i=$x"); i=$((i + 1)); done
          [ -z "$sv" ] || a+=("+vsaif=$sv")
          ./simv +prog="$p" +n=$i +tag=_fpga_net +out="$PWD" "${a[@]}" -l sim.log > /dev/null 2>&1; rc=$? ;;
    xsim) for x in $(defs "$d/.now") QBT_GLS; do a+=(-d "$x"); done
          xvlog -sv "${a[@]}" "$TB/tb_qb_chip.sv" > xvlog_tb.log 2>&1 || { grep -m 20 ERROR xvlog_tb.log; return 1; }
          xvlog "$d/qb_chip_funcsim.v" "$XILINX_VIVADO/data/verilog/src/glbl.v" > xvlog_net.log 2>&1 || { grep -m 20 ERROR xvlog_net.log; return 1; }
          xelab -L unisims_ver -relax ${QB_FPGA_XELAB:--mt off} --timescale 1us/1ps -s qb_chip_net tb_qb_chip glbl > xelab.log 2>&1 || { grep -m 20 ERROR xelab.log; return 1; }
          a=(); for x in "$@"; do a+=(-testplusarg "dir$i=$x"); i=$((i + 1)); done
          xsim qb_chip_net -R -testplusarg "prog=$p" -testplusarg "n=$i" -testplusarg tag=_fpga_net -testplusarg "out=$PWD" "${a[@]}" > sim.log 2>&1; rc=$? ;;
    *)    echo "QB_FPGA_FAIL: QB_FPGA_SIM=$s (vcs | xsim)"; return 1 ;;
    esac
    [ -f sim.log ] && grep -E 'QB_CHIP|MISMATCH|ERROR|Error|Fatal' sim.log | head -60
    if [ $rc != 0 ] || ! grep -q '^QB_CHIP_TB GLS .* PASS$' sim.log 2> /dev/null; then
        [ -z "$sv" ] || rm -f "$sv"; echo "QB_FPGA_FAIL: $s exit status $rc (must be 0) or no PASS line in $PWD/sim.log"; return 1
    fi
    [ -z "$sv" ] && return 0
    [ -s "$sv" ] || { echo "QB_FPGA_FAIL: no SAIF $sv"; return 1; }
    { grep '^QB_CHIP_TB GLS .* PASS$' sim.log; echo "synth.dcp $n"
      echo "saif $(md5sum < "$sv" | cut -c1-32)"; } > "$sv.ok"
}
# saif_ok <saif> <dcp>: <saif> is the SAIF of a PASS sim run of the synth.dcp next to <dcp> (<saif>.ok of sim)
saif_ok() {
    local k=$1.ok
    { [ -f "$k" ] && grep -q '^QB_CHIP_TB GLS .* PASS$' "$k"; } || { echo "QB_FPGA_FAIL: SAIF $1 without a PASS sim run ($k)"; return 1; }
    [ "$(sed -n 's/^saif //p' "$k")" = "$(md5sum < "$1" | cut -c1-32)" ] || { echo "QB_FPGA_FAIL: SAIF $1 is not the one of $k"; return 1; }
    [ "$(sed -n 's/^synth.dcp //p' "$k")" = "$(md5sum < "$(dirname "$2")/synth.dcp" | cut -c1-32)" ] ||
        { echo "QB_FPGA_FAIL: $k: the simulated synth.dcp is not $(dirname "$2")/synth.dcp"; return 1; }
}
# synth <dir>: srcs.tcl of the tree, the synth step; on a pass <dir>/synth.dcp.src gets the md5 of the sources (srcs_hash of
# srcs.tcl, as read: checked by synth_ok) and of synth.dcp
synth() {
    local m
    srcs "$1" && m=$(srcs_hash "$1/srcs.tcl") && vivado_run "$1" synth || return 1
    [ "$(srcs_hash "$1/srcs.tcl")" = "$m" ] || { echo "QB_FPGA_FAIL: the sources of $1/srcs.tcl changed during synth"; return 1; }
    { echo "sources $m"; echo "synth.dcp $(md5sum < "$1/synth.dcp" | cut -c1-32)"; } > "$1/synth.dcp.src"
}
# synth_ok <dir> <srcs.tcl>: <dir>/synth.dcp is the output of a passed synth of exactly these sources (<dir>/synth.dcp.src)
synth_ok() {
    local k=$1/synth.dcp.src
    [ -f "$1/synth.dcp" ] && [ -f "$k" ] || { echo "QB_FPGA_FAIL: no $1/synth.dcp with $k"; return 1; }
    [ "$(sed -n 's/^synth.dcp //p' "$k")" = "$(md5sum < "$1/synth.dcp" | cut -c1-32)" ] || { echo "QB_FPGA_FAIL: $k does not name $1/synth.dcp"; return 1; }
    [ "$(sed -n 's/^sources //p' "$k")" = "$(srcs_hash "$2")" ] ||
        { echo "QB_FPGA_FAIL: $1/synth.dcp was synthesised from other sources than $2 and the files it names ($k)"; return 1; }
}
# impl_gate <log>: the route checks of the impl log (QB_FPGA_* lines of flow.tcl, each required): route WNS / WHS >= 0,
# 0 unrouted (the OOC clock net apart), routing errors, DRC errors, latches, black boxes, route WPWS (pulse width) >= 0,
# check_timing no_clock, unconstrained_internal_endpoints, loops, latch_loops, multiple_clock, no_input_delay,
# no_output_delay, partial_output_delay (partial_input_delay is by design, clk.xdc: only listed) -> QB_FPGA_IMPL_PASS | QB_FPGA_IMPL_FAIL <reasons>; status 0 on PASS only
impl_gate() {
    awk '$1 == "QB_FPGA_UNROUTED" { s["unrouted"] = $2 } $1 == "QB_FPGA_ROUTE_ERRS" { s["route_errs"] = $2 }
        $1 == "QB_FPGA_DRC_ERRS" { s["drc_errs"] = $2 }
        $2 == "route" && $1 ~ /^QB_FPGA_(LATCH|BBOX|WNS|WHS|WPWS)$/ { s[tolower(substr($1, 9))] = $3 }
        $1 == "QB_FPGA_CHECK_TIMING" && $2 == "route" { for (i = 3; i < NF; i += 2) s[$i] = $(i + 1) }
        END { n = split("unrouted route_errs drc_errs latch bbox no_clock unconstrained_internal_endpoints loops latch_loops multiple_clock no_input_delay no_output_delay partial_output_delay wns whs wpws", k, " ")
              for (i = 1; i <= n; i++)
                  if (!(k[i] in s)) r = r " " k[i] "=missing"
                  else if (s[k[i]] !~ /^[-+]?[0-9]+(\.[0-9]*)?$/ || (i < n - 2 ? s[k[i]] != 0 : s[k[i]] < 0)) r = r " " k[i] "=" s[k[i]]
              print r == "" ? "QB_FPGA_IMPL_PASS" : "QB_FPGA_IMPL_FAIL" r; exit r != "" }' "$1"
}
# impl <dir>: the impl step of <dir>/synth.dcp (synth_ok_now: a synth of the sources of this tree) and its gate (impl_gate, after all reports / QB_FPGA lines); on a PASS
# <dir>/route.dcp.src gets the md5 of the synth.dcp read and of route.dcp (checked by power: dcp_ok)
impl() {
    local m
    synth_ok_now "$1" && m=$(md5sum < "$1/synth.dcp" | cut -c1-32) || return 1
    vivado_run "$1" impl || return 1
    [ "$(md5sum < "$1/synth.dcp" | cut -c1-32)" = "$m" ] || { echo "QB_FPGA_FAIL: $1/synth.dcp changed during impl"; return 1; }
    impl_gate "$1/impl.log" || return 1
    { echo "synth.dcp $m"; echo "route.dcp $(md5sum < "$1/route.dcp" | cut -c1-32)"; } > "$1/route.dcp.src"
}
# power_gate <power.log>: the SAIF-annotated power (QB_FPGA_POWER mode=saif of flow.tcl) has confidence High and >= 90 % of the
# design nets matched; the reason on stdout otherwise
power_gate() {
    awk '$1 == "QB_FPGA_POWER" && $2 == "mode=saif" { for (i = 3; i <= NF; i++) { split($i, a, "="); v[a[1]] = a[2] } f = 1 }
        END { split(v["matched"], m, "/")
              if (!f || m[2] <= 0 || m[1] !~ /^[0-9]+$/) { print "no SAIF power line with matched=a/b"; exit 1 }
              if (v["confidence"] != "High" || m[1] < 0.9 * m[2]) { printf "SAIF power confidence %s (High required), nets matched %s of %s (>= 90 %% required)\n", v["confidence"], m[1], m[2]; exit 1 } }' "$1"
}
# dcp_ok <dcp>: <dcp> is the route.dcp of a passed impl run of the synth.dcp next to it (<dcp>.src of impl), which is the output
# of a synth of the sources of this tree (synth_ok_now)
dcp_ok() {
    local k=$1.src d; d=$(dirname "$1")
    [ -f "$1" ] && [ -f "$k" ] || { echo "QB_FPGA_FAIL: $1 is not the output of a passed impl run (no $1 or $k)"; return 1; }
    [ "$(sed -n 's/^route.dcp //p' "$k")" = "$(md5sum < "$1" | cut -c1-32)" ] || { echo "QB_FPGA_FAIL: $1 is not the one of $k"; return 1; }
    [ "$(sed -n 's/^synth.dcp //p' "$k")" = "$(md5sum < "$d/synth.dcp" 2> /dev/null | cut -c1-32)" ] ||
        { echo "QB_FPGA_FAIL: $k: $1 is not implemented from $d/synth.dcp"; return 1; }
    synth_ok_now "$d"
}
step=${1:-}; dir=${2:-}
[ -n "$dir" ] && mkdir -p "$dir" && dir=$(cd "$dir" && pwd) || { sed -n '2,20p' "$0"; exit 1; }
case $step in
srcs)  srcs "$dir" ;;
synth) QB_FPGA_PART=${3:?part} QB_FPGA_PERIOD=${4:-10} synth "$dir" ;;
impl)  QB_FPGA_PERIOD=${3:?period} impl "$dir" ;;
power) saif=${5:+$dir/power.saif}; strip=${QB_FPGA_SAIF_STRIP:-tb_qb_chip/dut}
       rm -f "$dir/power.saif" && dcp_ok "${3:?dcp}" && { [ -z "$saif" ] || { saif_ok "$5" "${3:?dcp}" && saif_prep "$5" "$strip" "${4:?period}" "$saif"; }; } &&
       QB_FPGA_DCP=$(realpath "${3:?dcp}") QB_FPGA_PERIOD=$4 QB_FPGA_SAIF=$saif QB_FPGA_SAIF_STRIP=$strip vivado_run "$dir" power ${saif:+power_gate} ;;
rtlsim) shift 2; rtlsim "$dir" "$@" ;;
sim)   shift 2; sim "$dir" "$@" ;;
*)     sed -n '2,20p' "$0"; exit 1 ;;
esac || { echo "QB_FPGA_FAIL $step $dir"; exit 1; }
