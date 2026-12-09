#!/usr/bin/env bash
# qc18bacc FPGA track, single entry (Vivado non-project flow flow.tcl, out of context, top qb_chip; QB_FPGA_DESIGN: below):
#   run.sh synth  <dir> <part> [period]   synth_design of qb_chip.f on <part> -> synth.dcp, rpt/synth_*, srcs.tcl
#   run.sh impl   <dir> <period>          opt / place / phys_opt / route / phys_opt of synth.dcp -> route.dcp, rpt/route_*;
#                                         QB_FPGA_IMPL_PASS | QB_FPGA_IMPL_FAIL <reasons> (impl_gate)
#   run.sh power  <dir> <dcp> <period> [saif]  report_power of <dcp> (route.dcp of a PASS impl): vectorless, + SAIF-annotated
#                                         with <saif> (of a PASS sim of that same route.dcp; -> power.saif, saif_prep; <dir>/power.saif
#                                         is the output, not an input) -> rpt/power_*; a SAIF run needs confidence High and >= 90 %
#                                         of the design nets matched.  <dcp> and <saif> may be relative paths
#   run.sh sim    <dir> <prog> <img>...   bench hw/tb/run_tb_chip.sh's tb_qb_chip (gate-level mode QBT_GLS) on the functional
#                                         netlist of the ROUTED design (netlist step: write_verilog -mode funcsim of <dir>/route.dcp, so
#                                         after impl) -> <dir>/<sim>/{sim.log, logits_img<i>_fpga_net.txt}.  <dir> holds synth.dcp,
#                                         synth.dcp.src, srcs.tcl, route.dcp, route.dcp.src (copies of the synth and impl dirs are fine)
#   run.sh rtlsim <dir> <prog> <img>...   reference: the same bench (Verilator) on the RTL of qb_chip.f (>= 1 image; the bench refuses images with equal img.txt or equal logits.txt, tb_qb_chip.sv)
#                                         -> <dir>/qb_chip_fpga_rtl, <dir>/rtlsim/{sim_chip_fpga_rtl.log, logits_img<i>_fpga_rtl.txt}
#   run.sh blocksim <dir> [<arg>...]      a described design's block bench (block_* keys) on the functional netlist of the routed
#                                         <dir>/route.dcp (netlist step), <arg>s to its run script -> <dir>/blocksim/<sim>, <name>_blocksim.log(.ok)
#   run.sh srcs   <dir>                   only the resolved defines / sources (<dir>/srcs.tcl; refused next to a synth record)
#   run.sh check  <dir>                   verify every provenance record <dir>/*.src, <dir>/*.ok (prov_ok) and re-hash every out file
#   run.sh verdict <synth dir> <impl dir> <sim dir> <power dir>   QB_FPGA_VERDICT PASS part <p> period <ns> io <io> | FAIL io <io> [<reasons>] (verdict, below)
#   run.sh vectors <out> <ckpt> [<option>...]  (a design with sealed vectors, vec_* keys) the design's vector export into the
#                                         fresh <out>, then a seal vectors.seal in each vector dir it made (vectors, below)
#   run.sh vecs   <prog> <img>...         only verify sealed vector dirs: one QB_FPGA_VECTORS line each (vec_dirs); status 0 if all do
# Provenance: every artifact has a record (synth.dcp.src, route.dcp.src, qb_chip_funcsim.v.src (in route.dcp), <saif>.ok (in route.dcp and
# the netlist), power.src, <name>_blocksim.log.ok (in route.dcp and the netlist)) with
# "key <prov_key>", "part", "period", "out <basename> <md5>" (the artifact) and "in <basename> <md5>" (its direct inputs), "io".  prov_key =
# md5 of (a) the content of every file of prov_files: all files under qc18bacc/fpga, hw/rtl, hw/tb, every $HERE/<path> named
# in run.sh and hw/tb/run_tb_chip.sh (asic/flow/synth/run.sh: R10W; asic/tech files of QBT_TECH) and every file list /
# source qb_chip.f reaches (asic/tech/qb_chip_tech_r5e.f, ...); a missing one fails; (b) the part; (c) the period of the
# step that wrote the record; (d) the Vivado version (first line of vivado -version, once per run); (e) the absolute path
# of this qc18bacc tree; (f) the io of the record: QB_FPGA_IO for synth.dcp.src / route.dcp.src (impl refuses another value than
# the one synth.dcp was made with), - for the others; (g) the design (QB_FPGA_DESIGN: its realpath, - for qb_chip; its files are in
# (a)).  Files excluded from (a): __pycache__/, *.pyc, *.swp, *~.  Every consumer (impl, sim, blocksim, netlist, power, rtlsim, check) requires the record, an out entry with the
# md5 of the artifact, an in entry with the md5 of each input it reads (content, not location: copies between dirs are
# accepted; between hosts only at the same absolute tree path, (e)), and key = prov_key of the invoking tree with the record's part, period, io: the part comes from synth
# (synth.dcp.src) and is inherited by every later record; the period is that of the writing step (synth default 10 for
# synth.dcp; the impl period for route.dcp, netlist, SAIF and blocksim log; the power period for power.src, = the dcp clock, flow.tcl),
# so an impl period other than the synth period is legitimate.  Periods are normalised numbers (10, 10.0 and 1e1 are "10").  A step that writes a record also refuses a tree that
# changed while it ran (prov_same).  Each step first deletes its own outputs (and those that depend on them), before any
# check: a refused or failed step leaves no PASS-looking evidence.  <dir> must not lie inside qc18bacc/fpga or hw (or a root of the design).
# period in ns; port path budget QB_FPGA_IO x period (default 0.5, clk.xdc).  SAIF: the DUT instance path
# QB_FPGA_SAIF_STRIP (default the design's: tb_qb_chip/dut, the instance of hw/tb/tb_qb_chip.sv).  Vivado: QB_VIVADO_SETTINGS
# (settings64.sh, sourced when vivado is not on PATH); threads QB_FPGA_JOBS (default 8).  sim, blocksim: QB_FPGA_SIM vcs (default;
# VCS of QB_VCS_HOME, else PATH; extra compile options QB_FPGA_VCS, extra run options of simv QB_FPGA_SIMV, e.g. -fgp=num_threads:7,
# baked into the runner; a non-empty one of the two is recorded in sim.log) | xsim (extra xelab QB_FPGA_XELAB); QB_FPGA_SAIF=<file> (sim).
# Done = verdict: the GLS and SAIF that count are those of the routed netlist (there is no GLS of the synth netlist).
# Design: QB_FPGA_DESIGN=<description file> selects another design (design_load: top, file list, defines, bench, RTL-sim
# script, PASS-line tag, SAIF instance path, artifact name, block bench, extra provenance roots / files); unset = qb_chip as
# above.  The description, its benches (and what their file lists reach), its scripts, every file under its roots, every dep
# file and its realpath are in the provenance key.  A description without a bench (a sub-block) allows synth / impl / srcs /
# check only, and blocksim when it has a block bench.
# Sealed vectors (a description with vec_export / vec_src / vec_ckpt): sim, check and verdict accept only vector dirs made by
# the vectors step whose seal still verifies (vec_ok), the SAIF record names them, and a SAIF sim takes no QB_FPGA_SIMV / QB_FPGA_VCS.
# Log <dir>/<step>.log; exit non-zero unless Vivado exits 0 with QB_FPGA_DONE.
set -u
HERE=$(cd "$(dirname "$0")" && pwd); QROOT=$(dirname "$HERE"); TB=$QROOT/hw/tb
TROOT=$(dirname "$QROOT")    # the tree root: the vector export runs there (python3 -m), vec_src patterns are relative to it
# posnum <what> <value> [<max>]: <value> as a normalised number (10, 10.0 and 1e1 are "10") > 0 and, with <max>, <= <max>; else a
# QB_FPGA_FAIL line on stderr
posnum() {
    awk -v p="$2" -v m="${3:-}" 'BEGIN { if (p !~ /^([0-9]+(\.[0-9]*)?|\.[0-9]+)([eE][-+]?[0-9]+)?$/ || p + 0 <= 0 || (m != "" && p + 0 > m + 0)) exit 1; printf "%.10g\n", p + 0 }' ||
        { echo "QB_FPGA_FAIL: $1 '$2' is not a number > 0${3:+ and <= $3}" >&2; return 1; }
}
period() { posnum period "$1"; }
# port path budget / period (clk.xdc), 0 < io <= 1, normalised: in the key of synth and impl records
QB_FPGA_IO=$(posnum QB_FPGA_IO "${QB_FPGA_IO:-0.5}" 1) || exit 1
# The design (D_*): D_TOP top, D_FLIST file list, D_DEFS +define+ string appended to its defines, D_TB / D_TBTOP bench source /
# module, D_RTLSIM the RTL-sim script, D_TAG the bench's PASS-line tag, D_SAIF the DUT instance path of its SAIF, D_NAME the
# artifact name (<name>_funcsim.v), D_ROOTS directories hashed whole, D_FILE the description (empty: qb_chip), D_BENCH 1 when
# the chip-level steps (rtlsim, sim, power, verdict) are possible; the block bench (blocksim, D_BLOCK 1): D_BTB its file list,
# D_BTOP its module, D_BRUN its run script, D_BTAG its PASS-line tag; D_DEPS files hashed into the provenance key; sealed
# vectors (D_VEC_SEAL 1): D_VEC_EXPORT the python module of the vector export, D_VEC_SRC the path patterns (relative to TROOT)
# of the python sources that define the vectors, D_VEC_CKPT the sha256 of the one checkpoint of the design
D_ROOTS=(); D_DEPS=(); D_FILE=; D_BENCH=1; D_BLOCK=0; D_BTB=; D_BTOP=; D_BRUN=; D_BTAG=; D_VEC_SEAL=0; D_VEC_EXPORT=; D_VEC_SRC=(); D_VEC_CKPT=
# design_load <file>: the D_* of a description, one "<key> <value>" per line (# comments): top, flist (required), defines,
# name (default: top), tb, tb_top, rtlsim, tag, saif (all five or none), block_tb, block_top, block_run, block_tag (all four
# or none), root, dep (repeatable), vec_export, vec_src (repeatable), vec_ckpt (all or none; needs the bench); paths relative
# to the file, vec_src patterns (bash globs, * within a directory) relative to TROOT.  Any other key, a repeated one, a
# missing path or a malformed value fails
design_load() {
    local k v w d p seen=" "
    D_FILE=$(realpath -e "$1" 2> /dev/null) && [ -f "$D_FILE" ] || { echo "QB_FPGA_FAIL: QB_FPGA_DESIGN $1: no such file"; return 1; }
    d=$(dirname "$D_FILE"); D_TOP= D_FLIST= D_DEFS= D_TB= D_TBTOP= D_RTLSIM= D_TAG= D_SAIF= D_NAME=
    while read -r k v w || [ -n "$k" ]; do
        case $k in ''|'#'*) continue ;; esac
        [ -n "$v" ] && [ -z "$w" ] || { echo "QB_FPGA_FAIL: $D_FILE: '$k' needs one value"; return 1; }
        case $k in root|dep|vec_src) ;; *) [[ $seen != *" $k "* ]] || { echo "QB_FPGA_FAIL: $D_FILE: '$k' twice"; return 1; }; seen+="$k " ;; esac
        case $k in flist|tb|rtlsim|block_tb|block_run|root|dep) case $v in /*) p=$v ;; *) p=$d/$v ;; esac
                   p=$(realpath -e "$p" 2> /dev/null) || { echo "QB_FPGA_FAIL: $D_FILE: $k $v: missing"; return 1; } ;; esac
        case $k in
        top|tb_top|name|block_top) [[ $v =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { echo "QB_FPGA_FAIL: $D_FILE: $k '$v' is not a module name"; return 1; } ;;
        tag|block_tag) [[ $v =~ ^[A-Za-z0-9_]+$ ]] || { echo "QB_FPGA_FAIL: $D_FILE: $k '$v' (letters, digits, _)"; return 1; } ;;
        saif)    [[ $v =~ ^[A-Za-z0-9_]+(/[A-Za-z0-9_]+)*$ ]] || { echo "QB_FPGA_FAIL: $D_FILE: saif '$v' (a/b/..)"; return 1; } ;;
        defines) [[ $v =~ ^\+define\+[^+] ]] || { echo "QB_FPGA_FAIL: $D_FILE: defines '$v' (+define+A[=v]+...)"; return 1; } ;;
        flist|tb|rtlsim|block_tb|block_run|dep) [ -f "$p" ] || { echo "QB_FPGA_FAIL: $D_FILE: $k $p is not a file"; return 1; } ;;
        root)    [ -d "$p" ] || { echo "QB_FPGA_FAIL: $D_FILE: root $p is not a directory"; return 1; } ;;
        vec_export) [[ $v =~ ^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*$ ]] || { echo "QB_FPGA_FAIL: $D_FILE: vec_export '$v' is not a python module"; return 1; } ;;
        vec_src) [[ $v =~ ^[A-Za-z0-9_*?][A-Za-z0-9_.*?/-]*$ && /$v/ != */../* ]] || { echo "QB_FPGA_FAIL: $D_FILE: vec_src '$v' (relative path pattern, no ..)"; return 1; } ;;
        vec_ckpt) [[ $v =~ ^[0-9a-f]{64}$ ]] || { echo "QB_FPGA_FAIL: $D_FILE: vec_ckpt '$v' is not a sha256"; return 1; } ;;
        esac
        case $k in
        top) D_TOP=$v ;; flist) D_FLIST=$p ;; defines) D_DEFS=$v ;; name) D_NAME=$v ;; tb) D_TB=$p ;; tb_top) D_TBTOP=$v ;;
        rtlsim) D_RTLSIM=$p ;; tag) D_TAG=$v ;; saif) D_SAIF=$v ;; root) D_ROOTS+=("$p") ;; dep) D_DEPS+=("$p") ;;
        block_tb) D_BTB=$p ;; block_top) D_BTOP=$v ;; block_run) D_BRUN=$p ;; block_tag) D_BTAG=$v ;;
        vec_export) D_VEC_EXPORT=$v ;; vec_src) D_VEC_SRC+=("$v") ;; vec_ckpt) D_VEC_CKPT=$v ;;
        *) echo "QB_FPGA_FAIL: $D_FILE: unknown key '$k'"; return 1 ;;
        esac
    done < "$D_FILE"
    [ -n "$D_TOP" ] && [ -n "$D_FLIST" ] || { echo "QB_FPGA_FAIL: $D_FILE names no top or no flist"; return 1; }
    D_NAME=${D_NAME:-$D_TOP}
    case "$D_TB/$D_TBTOP/$D_RTLSIM/$D_TAG/$D_SAIF" in
    ////) D_BENCH=0 ;;
    */*/*/*/*) [ -n "$D_TB" ] && [ -n "$D_TBTOP" ] && [ -n "$D_RTLSIM" ] && [ -n "$D_TAG" ] && [ -n "$D_SAIF" ] ||
                   { echo "QB_FPGA_FAIL: $D_FILE: tb, tb_top, rtlsim, tag, saif: all or none"; return 1; } ;;
    esac
    case "$D_BTB/$D_BTOP/$D_BRUN/$D_BTAG" in
    ///) ;;
    */*/*/*) [ -n "$D_BTB" ] && [ -n "$D_BTOP" ] && [ -n "$D_BRUN" ] && [ -n "$D_BTAG" ] && D_BLOCK=1 ||
                 { echo "QB_FPGA_FAIL: $D_FILE: block_tb, block_top, block_run, block_tag: all or none"; return 1; } ;;
    esac
    case "$D_VEC_EXPORT/${#D_VEC_SRC[@]}/$D_VEC_CKPT" in
    /0/) ;;
    */*/*) [ -n "$D_VEC_EXPORT" ] && [ ${#D_VEC_SRC[@]} -gt 0 ] && [ -n "$D_VEC_CKPT" ] && [ "$D_BENCH" = 1 ] && D_VEC_SEAL=1 ||
               { echo "QB_FPGA_FAIL: $D_FILE: vec_export, vec_src, vec_ckpt: all or none, and only with a bench"; return 1; } ;;
    esac
}
if [ -n "${QB_FPGA_DESIGN:-}" ]; then
    design_load "$QB_FPGA_DESIGN" || exit 1
else
    # qb_chip: the chip defines of the ASIC chip build (asic/flow/synth/run.sh: R10W, then QB_TOP_PTR=1), read from that script
    R10W=$(sed -n "s/^R10W='\(.*\)'\$/\1/p" "$HERE/../asic/flow/synth/run.sh")
    [ -n "$R10W" ] || { echo "QB_FPGA_FAIL: no R10W in asic/flow/synth/run.sh"; exit 1; }
    D_TOP=qb_chip D_FLIST=$HERE/qb_chip.f D_DEFS=$R10W+QB_TOP_PTR=1 D_TB=$TB/tb_qb_chip.sv D_TBTOP=tb_qb_chip D_RTLSIM=$TB/run_tb_chip.sh
    D_TAG=QB_CHIP_TB D_SAIF=tb_qb_chip/dut D_NAME=qb_chip
fi
NL=${D_NAME}_funcsim.v       # the functional netlist of the routed design (netlist step)
BL=${D_NAME}_blocksim.log    # the simulator output of a PASS blocksim run (record <name>_blocksim.log.ok)
VSEAL=vectors.seal           # the seal of a vector dir (vectors step)
# chip <step>: the design has a bench (chip-level step)
chip() { [ "$D_BENCH" = 1 ] || { echo "QB_FPGA_FAIL: $1: the design $D_FILE has no bench (a sub-block: synth / impl / srcs / check only)"; return 1; }; }
# block <step>: the design has a block bench (blocksim)
block() { [ "$D_BLOCK" = 1 ] || { echo "QB_FPGA_FAIL: $1: the design ${D_FILE:-qb_chip} has no block bench (block_tb, block_top, block_run, block_tag)"; return 1; }; }

# flist <file list>: D <define> / S <source> / X <basename> / F <file list read> lines (syntax: qb_chip.f header)
flist() {
    local d a b
    [ -f "$1" ] || { echo "QB_FPGA_FAIL: missing file list $1" >&2; return 1; }
    d=$(cd "$(dirname "$1")" && pwd)
    sed 's#//.*##' "$1" | while read -r a b || [ -n "$a" ]; do
        case $a in
        '')        ;;
        +define+*) tr '+' '\n' <<< "${a#+define+}" | sed '/^$/d; s/^/D /' ;;
        -f)        [ -f "$d/$b" ] && echo "F $(realpath "$d/$b")" && flist "$d/$b" || return 1 ;;
        -x)        echo "X $b" ;;
        *)         [ -f "$d/$a" ] || { echo "QB_FPGA_FAIL: missing source $d/$a" >&2; return 1; }; echo "S $(realpath "$d/$a")" ;;
        esac
    done
}
# srcs <dir>: <dir>/srcs.tcl (QB_DEFS, QB_SRCS) of the design's file list + its defines (qb_chip: the chip defines)
srcs() {
    local l; l=$(flist "$D_FLIST") || return 1
    l+=$'\n'$(tr '+' '\n' <<< "${D_DEFS#+define+}" | sed '/^$/d; s/^/D /')
    { printf 'set QB_DEFS {%s}\n' "$(awk '$1 == "D" { printf " %s", $2 }' <<< "$l")"
      printf 'set QB_SRCS {%s}\n' "$(awk '$1 == "X" { x[$2] = 1 } $1 == "S" { s[++n] = $2 }
          END { for (i = 1; i <= n; i++) { b = s[i]; sub(/.*\//, "", b); if (!(b in x)) printf " %s", s[i] } }' <<< "$l")"
    } > "$1/srcs.tcl"
}
srcs_files() { sed -n 's/^set QB_SRCS {\(.*\)}$/\1/p' "$1"; }
# md5 <file>: its md5 (empty when missing)
md5() { [ -f "$1" ] && md5sum < "$1" | cut -c1-32; }
# prov_files: every file of the tree the flow and the bench read (sorted, absolute; fails on a missing one): all files under
# fpga, hw/rtl, hw/tb and the design's roots; every file $HERE/<path> named in run.sh and run_tb_chip.sh (a named directory must
# lie in those three); every file list / source that the design's file list or its block bench file list reaches (flist); the
# description, bench, RTL-sim script, block bench run script and dep files
prov_files() {
    local f p l=() s b=
    for f in "$HERE/run.sh" "$TB/run_tb_chip.sh"; do
        for p in $(grep -o '\$HERE/[A-Za-z0-9_./-]*' "$f" | sort -u); do
            p=$(realpath -m "$(dirname "$f")/${p#\$HERE/}")
            if [ -d "$p" ]; then
                case $p/ in "$QROOT/fpga/"*|"$QROOT/hw/rtl/"*|"$QROOT/hw/tb/"*) ;;
                *) echo "QB_FPGA_FAIL: $f names the directory $p, outside fpga, hw/rtl, hw/tb" >&2; return 1 ;; esac
            else
                [ -f "$p" ] || { echo "QB_FPGA_FAIL: $f names $p: missing" >&2; return 1; }
                l+=("$p")
            fi
        done
    done
    s=$(flist "$D_FLIST") || return 1
    [ -z "$D_BTB" ] || b=$(flist "$D_BTB") || return 1
    { find "$QROOT/fpga" "$QROOT/hw/rtl" "$QROOT/hw/tb" ${D_ROOTS[@]+"${D_ROOTS[@]}"} -type f ! -path '*/__pycache__/*' ! -name '*.pyc' ! -name '*.swp' ! -name '*~'
      printf '%s\n' "${l[@]}"; awk '$1 == "F" || $1 == "S" { print $2 }' <<< "$s"$'\n'"$b"
      for f in "$D_FILE" "$D_TB" "$D_RTLSIM" "$D_BTB" "$D_BRUN" ${D_DEPS[@]+"${D_DEPS[@]}"}; do [ -z "$f" ] || echo "$f"; done; } |
        xargs realpath -e | sort -u
}
# prov_init: PROV_D (md5 of the md5sum lines of prov_files) and PROV_V (Vivado version), computed once per run
prov_init() {
    local l m
    [ -n "${PROV_D:-}" ] && return 0
    l=$(prov_files) && [ -n "$l" ] && m=$(xargs md5sum <<< "$l") || { echo "QB_FPGA_FAIL: the provenance files of $QROOT"; return 1; }
    vivado_env; PROV_V=$(vivado -version 2> /dev/null | head -1)
    [ -n "$PROV_V" ] || { echo "QB_FPGA_FAIL: no vivado -version"; return 1; }
    PROV_D=$(md5sum <<< "$m" | cut -c1-32)
}
# prov_key <part> <period> <io>: the provenance key of this tree (prov_init) in that step context (run.sh header); <io> = the port
# path budget of the record (QB_FPGA_IO: synth, impl), - for a record that does not depend on it; the design is the
# description's path (- for qb_chip), so a record of one design is refused under another
prov_key() { printf 'files %s\npart %s\nperiod %s\nio %s\nvivado %s\ntree %s\ndesign %s\n' "$PROV_D" "$1" "$2" "$3" "$PROV_V" "$QROOT" "${D_FILE:--}" | md5sum | cut -c1-32; }
# prov_same: the tree and the Vivado version are still those of prov_init (no change while the step ran)
prov_same() {
    local d=$PROV_D v=$PROV_V; PROV_D=
    prov_init && [ "$PROV_D" = "$d" ] && [ "$PROV_V" = "$v" ] || { echo "QB_FPGA_FAIL: the tree $QROOT or Vivado changed during the step"; return 1; }
}
# prov_write <record> <part> <period> <io> <extra line> <out>... [-- <in>...]: the record (<extra line> first unless empty), written
# atomically; every out / in file must exist
prov_write() {
    local r=$1 p=$2 t=$3 o=$4 x=$5 io=out f; shift 5
    for f; do [ "$f" = -- ] || [ -f "$f" ] || { echo "QB_FPGA_FAIL: record $r: no $f"; return 1; }; done
    { [ -z "$x" ] || echo "$x"; echo "key $(prov_key "$p" "$t" "$o")"; echo "part $p"; echo "period $t"; echo "io $o"
      for f; do if [ "$f" = -- ]; then io=in; else echo "$io $(basename "$f") $(md5 "$f")"; fi; done
    } > "$r.tmp" && mv -f "$r.tmp" "$r" || { rm -f "$r.tmp"; echo "QB_FPGA_FAIL: record $r"; return 1; }
}
# rec <record> <field>: a field of a record
rec() { sed -n "s/^$2 //p" "$1"; }
# prov_ok <record> <artifact> [<input>...]: <record> exists, has an out entry with the md5 of <artifact> and an in entry with
# the md5 of each <input> (content, not location: records and artifacts may be copied between dirs / hosts of the same tree
# path), and its key is the prov_key of this tree with the record's part, period and io
prov_ok() {
    local r=$1 a k m; shift
    prov_init || return 1
    [ -f "$r" ] || { echo "QB_FPGA_FAIL: no provenance record $r"; return 1; }
    k=out
    for a; do
        m=$(md5 "$a") && awk -v k=$k -v m="$m" '$1 == k && $3 == m { e = 1 } END { exit !e }' "$r" ||
            { echo "QB_FPGA_FAIL: $a is not the $k file of $r (other content or missing)"; return 1; }
        k=in
    done
    [ -n "$(rec "$r" part)" ] && [ -n "$(rec "$r" period)" ] && [ -n "$(rec "$r" io)" ] &&
        [ "$(rec "$r" key)" = "$(prov_key "$(rec "$r" part)" "$(rec "$r" period)" "$(rec "$r" io)")" ] ||
        { echo "QB_FPGA_FAIL: $r: its key is not that of this tree $QROOT (files, $PROV_V${D_FILE:+, design $D_FILE}) at its part / period / io"; return 1; }
}
# clean <dir> <step>: the step's previous outputs and those of the steps that read them (first, before any check).  The routed
# netlist, and with it every SAIF record of <dir> (*.saif, *.saif.ok at any depth), the sim and the blocksim outputs, depends on route.dcp
clean() {
    local p='power.log rpt/power_* power.saif power.src' i='place.dcp route.dcp route.dcp.src impl.log rpt/route_*' o
    local n="${D_NAME}_funcsim.v ${D_NAME}_funcsim.v.src netlist.log" r='rtlsim/sim_chip_fpga_rtl.log rtlsim/logits_img*_fpga_rtl.txt'
    local s='vcs/sim.log xsim/sim.log vcs/logits_img*_fpga_net.txt xsim/logits_img*_fpga_net.txt' b="$BL $BL.ok"
    case $2 in
    synth)    o="srcs.tcl synth.dcp synth.dcp.src synth.log rpt/synth_* $i $p $n $r $b"; rm -rf "$1/vcs" "$1/xsim" "$1/blocksim" || return 1 ;;
    impl)     o="$i $p $n $b"; rm -rf "$1/vcs" "$1/xsim" "$1/blocksim" || return 1 ;;
    netlist)  o="$n $b"; rm -rf "$1/blocksim" || return 1 ;;
    sim)      o=$s ;;
    blocksim) o=$b; rm -rf "$1/blocksim" || return 1 ;;
    power)    o=$p ;;
    rtlsim)   o=$r ;;
    esac
    case $2 in synth|impl|netlist|sim) find "$1" -type f \( -name '*.saif' -o -name '*.saif.ok' \) -delete || return 1 ;; esac
    (cd "$1" && rm -f $o)
}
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
# vivado_run <dir> <step> [<gate>]: (outputs deleted by clean) pass = Vivado exit status 0 and QB_FPGA_DONE <step> in the log
# of this run, and <gate> (a function of the log) passing: a failing gate prints the QB_FPGA lines without the DONE line, then
# its reason
vivado_run() {
    local rc why
    vivado_env
    cd "$1" && rm -f "$2.log" || return 1
    QB_FPGA_STEP=$2 QB_FPGA_XDC=$HERE/clk.xdc QB_FPGA_JOBS=${QB_FPGA_JOBS:-8} QB_FPGA_IO=$QB_FPGA_IO QB_FPGA_TOP=$D_TOP QB_FPGA_NAME=$D_NAME \
        vivado -mode batch -nojournal -log "$2.log" -source "$HERE/flow.tcl" < /dev/null > /dev/null 2>&1; rc=$?
    if [ $rc = 0 ] && [ -n "${3:-}" ]; then
        why=$("$3" "$2.log") || { grep -h '^QB_FPGA_' "$2.log" | grep -v "^QB_FPGA_DONE $2"; echo "QB_FPGA_FAIL: $why"; return 1; }
    fi
    [ -f "$2.log" ] && grep -h '^QB_FPGA_' "$2.log"
    [ $rc = 0 ] || { echo "QB_FPGA_FAIL: vivado $2 exit status $rc"; return 1; }
    grep -q "^QB_FPGA_DONE $2" "$2.log"
}
vivado_env() { command -v vivado > /dev/null || { set +u; . "${QB_VIVADO_SETTINGS:?vivado not on PATH and no QB_VIVADO_SETTINGS}"; set -u; }; }
# GLS_PASS: the bench's gate-level PASS line (grep -E) with the design's tag: all images done and pairwise distinct (tb_qb_chip.sv),
# so an old bench without the distinct-images check never passes
GLS_PASS="^$D_TAG GLS images ([0-9]+) done \\1 .* distinct \\1 .*PASS\$"
# BLOCK_PASS: the block bench's netlist-mode PASS line (grep -E) with the design's block tag: at least one check, no error
BLOCK_PASS="^$D_BTAG GLS vectors [0-9]+ checks [1-9][0-9]* err 0 PASS\$"
# vcs_env: QB_VCS_HOME first on PATH when set (another tool named vcs may already be on PATH)
vcs_env() { [ -z "${QB_VCS_HOME:-}" ] || { export VCS_HOME=$QB_VCS_HOME; PATH=$VCS_HOME/bin:$PATH; }; vcs -ID > /dev/null 2>&1 || { echo "QB_FPGA_FAIL: no Synopsys vcs (QB_VCS_HOME)"; return 1; }; }
defs() { sed -n 's/^set QB_DEFS {\(.*\)}$/\1/p' "$1/srcs.tcl"; }
# rtlsim <dir> <prog> <img>... (>= 1): the shared bench script builds the hw/rtl sources itself (its list must be the hw/rtl part
# of srcs.tcl: checked), the FPGA memories are added as extra Verilator sources, the defines are those of srcs.tcl.
# Its srcs.tcl is <dir>/rtlsim/srcs.tcl of the current tree (<dir>/srcs.tcl belongs to synth.dcp); when <dir> has a synth.dcp or
# a synth.dcp.src, prov_ok of synth.dcp.src (same tree, so the same sources).  QBT_TECH=0 (the FPGA sources, never the bench's
# ASIC builds).  All outputs (log, logits) are in <dir>/rtlsim; pass = the bench's exit status 0 and its PASS line for this
# many images in that log.
# A described design (QB_FPGA_DESIGN): its RTL-sim script gets the sources and defines of <dir>/rtlsim/srcs.tcl itself (so no
# list check: the script builds exactly what synth reads), run as <script> <prog> <img>... with QB_FPGA_SRCS, QB_FPGA_DEFS (space
# separated), QB_FPGA_TB, QB_FPGA_TB_TOP, QB_FPGA_OUT=<dir>/rtlsim, QB_FPGA_TAG=_fpga_rtl; its stdout + stderr are the log
rtlsim() {
    local d=$1 r=$1/rtlsim s x=() nr rc=0; shift
    clean "$d" rtlsim && chip rtlsim || return 1
    [ $# -ge 2 ] || { echo "QB_FPGA_FAIL: rtlsim <dir> <prog> <img>... (at least one image)"; return 1; }
    { [ ! -e "$d/synth.dcp" ] && [ ! -e "$d/synth.dcp.src" ]; } || prov_ok "$d/synth.dcp.src" "$d/synth.dcp" "$d/srcs.tcl" || return 1
    mkdir -p "$r" && srcs "$r" || return 1
    if [ -n "$D_FILE" ]; then
        QB_FPGA_SRCS=$(srcs_files "$r/srcs.tcl" | xargs) QB_FPGA_DEFS=$(defs "$r" | xargs) QB_FPGA_TB=$D_TB QB_FPGA_TB_TOP=$D_TBTOP \
            QB_FPGA_OUT=$r QB_FPGA_TAG=_fpga_rtl "$D_RTLSIM" "$@" > "$r/sim_chip_fpga_rtl.log" 2>&1 || rc=$?
        grep -m 60 -E "^$D_TAG|MISMATCH|Error|error|fatal" "$r/sim_chip_fpga_rtl.log"
        [ $rc = 0 ] || { echo "QB_FPGA_FAIL: $D_RTLSIM exit status $rc"; return 1; }
        grep -q "^$D_TAG images $(($# - 1)) done $(($# - 1)) .* distinct $(($# - 1)) PASS\$" "$r/sim_chip_fpga_rtl.log" ||
            { echo "QB_FPGA_FAIL: no $D_TAG PASS line of $(($# - 1)) distinct images in $r/sim_chip_fpga_rtl.log"; return 1; }
        return
    fi
    for s in $(srcs_files "$r/srcs.tcl"); do
        case $s in
        */hw/rtl/*) grep -q "\"\$RTL/$(basename "$s")\"" "$TB/run_tb_chip.sh" || { echo "QB_FPGA_FAIL: run_tb_chip.sh does not build $s"; return 1; } ;;
        *)          x+=("$s") ;;
        esac
    done
    nr=$(grep -o '"\$RTL/[A-Za-z0-9_]*\.sv"' "$TB/run_tb_chip.sh" | sort -u | wc -l)
    [ "$nr" = "$(grep -o '/hw/rtl/[A-Za-z0-9_]*\.sv' "$r/srcs.tcl" | sort -u | wc -l)" ] || { echo "QB_FPGA_FAIL: run_tb_chip.sh builds $nr hw/rtl sources, srcs.tcl names others"; return 1; }
    export QB_TB_WORK=$d QBT_TAG=_fpga_rtl QBT_OUT=$r QBT_TECH=0
    QBT_DEFS="+define+$(defs "$r" | xargs | tr ' ' '+')" QBT_VFLAGS="${x[*]}" "$TB/run_tb_chip.sh" build || return 1
    "$TB/run_tb_chip.sh" run "$@" || return 1
    grep -q "^$D_TAG images $(($# - 1)) done $(($# - 1)) .* distinct $(($# - 1)) PASS\$" "$r/sim_chip_fpga_rtl.log"
}
# null_names <netlist>: fails on a (null) anywhere in a name (the pattern of saif_prep: Vivado's name of an unnamed RTL scope, a
# nested loop without a labelled begin block), with the count and the first name; caught here and not only by saif_prep after the GLS
null_names() {
    awk '/\(null\)/ { n++; if (!f) { match($0, /[^ \t]*\(null\)[^ \t]*/); f = substr($0, RSTART, RLENGTH) } }
         END { if (n) { printf "QB_FPGA_FAIL: %s: %d lines with (null)-named entries (unnamed RTL scopes), first %s\n", FILENAME, n, f; exit 1 } }' "$1"
}
# netlist <dir>: the netlist step of <dir>/route.dcp (dcp_ok: the route.dcp of a PASS impl): write_verilog -mode funcsim of the
# routed design, refused with a (null) name (null_names); on a pass <name>_funcsim.v.src (part / period of route.dcp.src, in route.dcp)
netlist() {
    local k=$1/route.dcp.src
    clean "$1" netlist && dcp_ok "$1/route.dcp" && vivado_run "$1" netlist && null_names "$1/$NL" && prov_same && dcp_ok "$1/route.dcp" &&
        prov_write "$1/$NL.src" "$(rec "$k" part)" "$(rec "$k" period)" - "" "$1/$NL" -- "$1/route.dcp"
}
# gls_netlist <dir>: dcp_ok of <dir>/route.dcp and its functional netlist <name>_funcsim.v: the netlist step unless prov_ok of
# <name>_funcsim.v.src from this route.dcp (the input of sim and blocksim)
gls_netlist() {
    dcp_ok "$1/route.dcp" || return 1
    prov_ok "$1/$NL.src" "$1/$NL" "$1/route.dcp" > /dev/null || netlist "$1" || return 1
    prov_ok "$1/$NL.src" "$1/$NL" "$1/route.dcp"
}
# gls_build <dir> <sim dir> <bench top> <defines> <bench source>...: (after gls_netlist) the bench sources with <defines> (space
# separated) + the netlist <dir>/<name>_funcsim.v + glbl on the UNISIM models of the Vivado install, compiled by QB_FPGA_SIM (vcs:
# default; xsim) in <sim dir> (made; the current directory afterwards).  The benches have no timescale; they get 1 us, so glbl's
# power-on GSR (100 ns, register INIT values) ends long before their first clock edge / input change (with 1 ns the GSR would
# swallow the first writes of the chip bench).  Functional: no specify paths / timing checks.  Writes the runner <sim dir>/bench:
# "bench <plusarg>..." runs the compiled bench with these plusargs (xsim: -testplusarg), its output on stdout and appended to
# <sim dir>/sim.log (deleted first), followed there by the line "QB_FPGA_BENCH_EXIT <status>"; exit status = the simulator's
# (vcs: QB_FPGA_SIMV, space separated run options of simv, stand in the runner in front of the plusargs; with QB_FPGA_VCS or
# QB_FPGA_SIMV non-empty the runner first appends "QB_FPGA_SIM_OPTS compile '<QB_FPGA_VCS>' run '<QB_FPGA_SIMV>'" to sim.log, so a
# result traces to its options; xsim has no such options: a non-empty QB_FPGA_SIMV is refused).
gls_build() {
    local d=$1 w=$2 top=$3 dv=$4 x a=() o r rec=; shift 4
    case ${QB_FPGA_SIM:-vcs} in vcs|xsim) ;; *) echo "QB_FPGA_FAIL: QB_FPGA_SIM=$QB_FPGA_SIM (vcs | xsim)"; return 1 ;; esac
    [ -z "${QB_FPGA_SIMV:-}" ] || [ "${QB_FPGA_SIM:-vcs}" = vcs ] || { echo "QB_FPGA_FAIL: QB_FPGA_SIMV is for QB_FPGA_SIM=vcs"; return 1; }
    vivado_env
    mkdir -p "$w" && cd "$w" && rm -f sim.log bench || return 1
    case ${QB_FPGA_SIM:-vcs} in
    vcs)  vcs_env || return 1
          for x in $dv; do a+=("+define+$x"); done
          vcs -full64 -sverilog -timescale=1us/1ps "${a[@]}" "$@" "$d/$NL" \
              "$XILINX_VIVADO/data/verilog/src/glbl.v" -y "$XILINX_VIVADO/data/verilog/src/unisims" +libext+.v \
              -top "$top" -top glbl +nospecify +notimingcheck -j"${QB_FPGA_JOBS:-8}" ${QB_FPGA_VCS:-} -o simv -l vcs.log \
              > /dev/null 2>&1 || { grep -m 20 -A 3 'Error-' vcs.log; return 1; }
          read -ra o <<< "${QB_FPGA_SIMV:-}"
          r="./simv ${o[*]:+$(printf '%q ' "${o[@]}")}\"\$@\""
          [ -z "${QB_FPGA_VCS:-}${QB_FPGA_SIMV:-}" ] || rec="QB_FPGA_SIM_OPTS compile '${QB_FPGA_VCS:-}' run '${QB_FPGA_SIMV:-}'" ;;
    xsim) for x in $dv; do a+=(-d "$x"); done
          xvlog -sv "${a[@]}" "$@" > xvlog_tb.log 2>&1 || { grep -m 20 ERROR xvlog_tb.log; return 1; }
          xvlog "$d/$NL" "$XILINX_VIVADO/data/verilog/src/glbl.v" > xvlog_net.log 2>&1 || { grep -m 20 ERROR xvlog_net.log; return 1; }
          xelab -L unisims_ver -relax ${QB_FPGA_XELAB:--mt off} --timescale 1us/1ps -s "${D_NAME}_net" "$top" glbl > xelab.log 2>&1 || { grep -m 20 ERROR xelab.log; return 1; }
          r="a=(); for x; do a+=(-testplusarg \"\${x#+}\"); done; xsim ${D_NAME}_net -R \"\${a[@]}\"" ;;
    esac
    { echo '#!/usr/bin/env bash'
      echo "# runner of the bench compiled by run.sh gls_build: <plusarg>... -> the simulator; output on stdout and to sim.log"
      printf 'cd %q || exit 1\n' "$w"
      [ -z "$rec" ] || printf 'echo %q >> sim.log\n' "$rec"
      echo "{ $r; } 2>&1 | tee -a sim.log; rc=\${PIPESTATUS[0]}"
      echo 'echo "QB_FPGA_BENCH_EXIT $rc" >> sim.log; exit $rc'
    } > bench && chmod +x bench
}
# vec_on <step>: the design has sealed vectors (vec_* keys)
vec_on() { [ "$D_VEC_SEAL" = 1 ] || { echo "QB_FPGA_FAIL: $1: the design ${D_FILE:-qb_chip} has no sealed vectors (vec_export, vec_src, vec_ckpt)"; return 1; }; }
vec_sha() { sha256sum < "$1" | cut -c1-64; }
# vec_src: the digest of the python sources that define the vectors = sha256 of the sha256sum lines (paths relative to TROOT) of
# the sorted files that the vec_src patterns match in TROOT (each must match); a host without python recomputes it from a tree
# holding those files: cd <tree root> && printf '%s\n' <vec_src patterns> | LC_ALL=C sort -u | xargs -d '\n' sha256sum | sha256sum
vec_src() (
    set -o pipefail; shopt -s nullglob; cd "$TROOT" || exit 1
    for p in "${D_VEC_SRC[@]}"; do
        f=($p); [ ${#f[@]} -gt 0 ] || { echo "QB_FPGA_FAIL: vec_src $p matches no file in $TROOT" >&2; exit 1; }
        printf '%s\n' "${f[@]}"
    done | LC_ALL=C sort -u | xargs -d '\n' sha256sum | sha256sum | cut -c1-64
)
# vec_ok <dir>: <dir> is a vector dir of the vectors step that still verifies: its seal (vectors step) lists every other entry of
# <dir> with its sha256 and they match, its export is vec_export, its src the vec_src digest of this tree, its ckpt vec_ckpt;
# prints "<sha256 of the seal> <src> <ckpt>"
vec_ok() {
    local d=$1 s=$1/$VSEAL v w
    [ -d "$d" ] && [ -f "$s" ] || { echo "QB_FPGA_FAIL: $d: not a vector dir with a seal $VSEAL (run.sh vectors)"; return 1; }
    v=$(vec_src) || { echo "QB_FPGA_FAIL: no vec_src digest of $TROOT"; return 1; }
    [ "$(rec "$s" export)" = "$D_VEC_EXPORT" ] || { echo "QB_FPGA_FAIL: $s: export '$(rec "$s" export)', not vec_export $D_VEC_EXPORT"; return 1; }
    [ "$(rec "$s" src)" = "$v" ] || { echo "QB_FPGA_FAIL: $s: python sources '$(rec "$s" src)', those of $TROOT are $v"; return 1; }
    [ "$(rec "$s" ckpt)" = "$D_VEC_CKPT" ] || { echo "QB_FPGA_FAIL: $s: checkpoint '$(rec "$s" ckpt)', not vec_ckpt $D_VEC_CKPT"; return 1; }
    [ "$(awk '$1 == "file" { print $3 }' "$s" | LC_ALL=C sort)" = "$(find "$d" -mindepth 1 -maxdepth 1 ! -name "$VSEAL" -printf '%f\n' | LC_ALL=C sort)" ] ||
        { echo "QB_FPGA_FAIL: $d: its entries are not the files of its seal"; return 1; }
    w=$(cd "$d" && awk '$1 == "file" { print $2 "  " $3 }' "$VSEAL" | sha256sum --strict --quiet -c 2>&1) ||
        { echo "QB_FPGA_FAIL: $d: files other than sealed: $(tr '\n' ' ' <<< "$w")"; return 1; }
    echo "$(vec_sha "$s") $v $D_VEC_CKPT"
}
# vec_dirs <prog> <img>...: vec_ok of each dir; per dir "QB_FPGA_VECTORS <role> <seal sha256> <src> <ckpt> <dir>", role prog, img0,
# img1, ... (the position: +dir<i> of the bench)
vec_dirs() {
    local i=-1 d w
    for d; do
        w=$(vec_ok "$d") || { echo "$w"; return 1; }
        echo "QB_FPGA_VECTORS $([ $i -lt 0 ] && echo prog || echo img$i) $w $d"; i=$((i + 1))
    done
}
# vec_rec <SAIF record>: its lines "vec <role> <seal sha256> <dir>" (sim), one per vector dir of the run (prog + each image of its
# PASS line), each dir still vec_ok with that seal; prints their QB_FPGA_VECTORS lines (vec_dirs)
vec_rec() {
    local k o h d w l= n=0
    while read -r k o h d; do
        [ "$k" = vec ] || continue
        w=$(vec_ok "$d") || { echo "$w"; return 1; }
        [ "${w%% *}" = "$h" ] || { echo "QB_FPGA_FAIL: $1: $o $d has another seal than that of the run"; return 1; }
        l+="QB_FPGA_VECTORS $o $w $d"$'\n'; n=$((n + 1))
    done < "$1"
    [ "$n" = "$(awk 'NR == 1 { print $4 + 1 }' "$1")" ] ||
        { echo "QB_FPGA_FAIL: $1: $n vector lines, not prog + one per image of its PASS line (sealed vectors)"; return 1; }
    printf '%s' "$l"
}
# vectors <out> <ckpt> [<option>...]: (vec_on) python3 -E -s -m <vec_export> <ckpt> <out> <option>... run in TROOT into <out>, refused
# when <out> is not empty (no dir made otherwise is ever sealed); the checkpoint and the vec_src digest must not change while it
# runs; <out>/prog must exist and every entry of <out> be a dir of files named [A-Za-z0-9_.-]; then each gets its seal, plain
# text: "export <vec_export>", "src <vec_src digest>", "ckpt <sha256 of <ckpt>>", "args <the export arguments, %q>", one
# "file <sha256> <name>" per file; then vec_ok of each dir (QB_FPGA_VECTORS lines, role = dir name; fails unless <ckpt> is vec_ckpt)
vectors() {
    local o=$1 c h v a d l w; shift
    vec_on vectors || return 1
    [ $# -ge 1 ] || { echo "QB_FPGA_FAIL: vectors <out> <ckpt> [<option>...]"; return 1; }
    [ -z "$(ls -A "$o")" ] || { echo "QB_FPGA_FAIL: vectors: $o is not empty (the export writes a fresh dir)"; return 1; }
    c=$(realpath -e "$1") && [ -f "$c" ] || { echo "QB_FPGA_FAIL: vectors: no checkpoint file $1"; return 1; }; shift
    h=$(vec_sha "$c") && v=$(vec_src) || return 1
    a=$(printf '%q ' "$c" "$o" "$@")
    (cd "$TROOT" && python3 -E -s -m "$D_VEC_EXPORT" "$c" "$o" "$@") || { echo "QB_FPGA_FAIL: vectors: python3 -E -s -m $D_VEC_EXPORT failed"; return 1; }
    [ "$(vec_sha "$c")" = "$h" ] && [ "$(vec_src)" = "$v" ] || { echo "QB_FPGA_FAIL: vectors: the checkpoint or the vec_src files changed during the export"; return 1; }
    [ -d "$o/prog" ] || { echo "QB_FPGA_FAIL: vectors: the export made no $o/prog"; return 1; }
    for d in "$o"/*; do
        l=$(find "$d" -mindepth 1 -maxdepth 1 -printf '%y %f\n')
        [ -d "$d" ] && [ ! -L "$d" ] && [ -n "$l" ] && ! awk -v s="$VSEAL" '$1 != "f" || NF != 2 || $2 !~ /^[A-Za-z0-9_.-]+$/ || $2 == s { e = 1 } END { exit !e }' <<< "$l" ||
            { echo "QB_FPGA_FAIL: vectors: $d is not a dir of files named [A-Za-z0-9_.-]"; return 1; }
        { printf 'export %s\nsrc %s\nckpt %s\nargs %s\n' "$D_VEC_EXPORT" "$v" "$h" "${a% }"
          (cd "$d" && cut -d' ' -f2 <<< "$l" | LC_ALL=C sort | xargs -d '\n' sha256sum) | awk '{ print "file", $1, $2 }'; } > "$d/$VSEAL" || return 1
    done
    for d in "$o"/*; do w=$(vec_ok "$d") || { echo "$w"; return 1; }; echo "QB_FPGA_VECTORS $(basename "$d") $w $d"; done
}
# vecs <prog> <img>...: (vec_on) only vec_dirs of the dirs, absolute (the pre-flight of a job, before synthesis)
vecs() {
    local m=() x
    vec_on vecs || return 1
    [ $# -ge 2 ] || { echo "QB_FPGA_FAIL: vecs <prog> <img>..."; return 1; }
    for x; do m+=("$(realpath -m "$x")"); done
    vec_dirs "${m[@]}"
}
# sim <dir> <prog> <img>...: gls_netlist, then the design's bench in its gate-level mode (QBT_GLS: ports only, no internal taps)
# with the defines of <dir>/srcs.tcl (an input of synth.dcp.src: those synth read) on the netlist (gls_build) in <dir>/<simulator>;
# the bench's clock period is 10 us, its first edge / host write at 5 us / 30 us.
# QB_FPGA_SAIF=<file> (vcs, >= 3 images): SAIF of the DUT instance (names of the netlist's top) over the inference
# window of image 1, [go of image 1, go of image 2), via the bench's QBT_VSAIF hook (QB_CHIP_VSAIF line of tb_qb_chip in sim.log).
# It, <file>.ok, sim.log and logits are deleted first; on a PASS run (simulator exit status 0 and the bench's PASS line)
# <file>.ok is its record: the PASS line, key / part / period of route.dcp.src, out the SAIF, in route.dcp and the netlist
# (checked by power: saif_ok), otherwise no SAIF is left.  <file> (its realpath) must end in .saif and not be power.saif (the
# output of power) nor an existing non-file.
# Sealed vectors (vec_on): every dir is vec_ok (vec_dirs) before the build and again, with the same lines, after the run; the
# SAIF record has, after its PASS line, one line "vec <role> <seal sha256> <dir>" per dir (vec_rec); a SAIF run refuses
# QB_FPGA_SIMV / QB_FPGA_VCS.  Every refusal that needs no simulation (arguments, SAIF name / simulator / images, options,
# vectors) comes before anything is deleted: a refused call leaves <dir> as it was.
sim() {
    local d=$1 p i=0 a=() x s=${QB_FPGA_SIM:-vcs} m=() sv= rc k=$1/route.dcp.src l= v0=; shift
    if [ -n "${QB_FPGA_SAIF:-}" ]; then
        sv=$(realpath -m "$QB_FPGA_SAIF") || return 1
        case $(basename "$sv") in power.saif|.saif) sv= ;; *.saif) ;; *) sv= ;; esac
        [ -n "$sv" ] && { [ ! -e "$sv" ] || [ -f "$sv" ]; } || { echo "QB_FPGA_FAIL: QB_FPGA_SAIF $QB_FPGA_SAIF: not a <name>.saif file name (power.saif is the output of power)"; return 1; }
    fi
    chip sim || return 1
    [ $# -ge 2 ] || { echo "QB_FPGA_FAIL: sim <dir> <prog> <img>..."; return 1; }
    if [ -n "$sv" ] && { [ "$s" != vcs ] || [ $# -lt 4 ]; }; then echo "QB_FPGA_FAIL: QB_FPGA_SAIF needs vcs and 3 images"; return 1; fi
    if [ -n "$sv" ] && [ "$D_VEC_SEAL" = 1 ] && [ -n "${QB_FPGA_SIMV:-}${QB_FPGA_VCS:-}" ]; then
        echo "QB_FPGA_FAIL: a SAIF run of sealed vectors takes no QB_FPGA_SIMV / QB_FPGA_VCS"; return 1
    fi
    for x in "$@"; do x=$(realpath -e "$x") || return 1; m+=("$x"); done     # the simulator runs in <dir>/<sim>
    if [ "$D_VEC_SEAL" = 1 ]; then v0=$(vec_dirs "${m[@]}") && echo "$v0" || { echo "$v0"; return 1; }; fi
    clean "$d" sim || return 1
    [ -z "$sv" ] || rm -f "$sv" "$sv.ok" || return 1
    p=${m[0]}; set -- "${m[@]:1}"
    gls_netlist "$d" && gls_build "$d" "$d/$s" "$D_TBTOP" "$(defs "$d") QBT_GLS${sv:+ QBT_VSAIF}" "$D_TB" || return 1
    for x in "$@"; do a+=("+dir$i=$x"); i=$((i + 1)); done
    [ -z "$sv" ] || a+=("+vsaif=$sv")
    ./bench +prog="$p" +n=$i +tag=_fpga_net +out="$PWD" "${a[@]}" > /dev/null; rc=$?
    [ -f sim.log ] && grep -E "${D_TAG%_TB}|MISMATCH|ERROR|Error|Fatal" sim.log | head -60
    if [ $rc != 0 ] || ! grep -Eq "$GLS_PASS" sim.log 2> /dev/null; then
        [ -z "$sv" ] || rm -f "$sv"; echo "QB_FPGA_FAIL: $s exit status $rc (must be 0) or no PASS line in $PWD/sim.log"; return 1
    fi
    [ -z "$sv" ] && return 0
    [ -s "$sv" ] || { echo "QB_FPGA_FAIL: no SAIF $sv"; return 1; }
    if [ "$D_VEC_SEAL" = 1 ]; then
        l=$(vec_dirs "${m[@]}") && [ "$l" = "$v0" ] || { echo "$l"; echo "QB_FPGA_FAIL: the vector dirs changed during the run"; rm -f "$sv"; return 1; }
        l=$'\n'$(sed 's/^QB_FPGA_VECTORS \([^ ]*\) \([^ ]*\) [^ ]* [^ ]* /vec \1 \2 /' <<< "$l")
    fi
    prov_same && dcp_ok "$d/route.dcp" && prov_write "$sv.ok" "$(rec "$k" part)" "$(rec "$k" period)" - "$(grep -E -m 1 "$GLS_PASS" sim.log)$l" \
        "$sv" -- "$d/route.dcp" "$d/$NL" || { rm -f "$sv"; return 1; }
}
# saif_ok <saif> <dcp>: <saif> is the SAIF of a PASS sim run (<saif>.ok of sim: prov_ok) of the netlist of <dcp> (a route.dcp)
saif_ok() {
    grep -Eq "$GLS_PASS" "$1.ok" 2> /dev/null || { echo "QB_FPGA_FAIL: SAIF $1 without a PASS sim run ($1.ok)"; return 1; }
    prov_ok "$1.ok" "$1" "$2"
}
# blocksim <dir> [<arg>...]: the block bench of a described design (block_* keys) on the functional netlist of <dir>/route.dcp:
# gls_netlist, gls_build of the sources of the block bench file list (defines of <dir>/srcs.tcl + QBT_GLS, top block_top) in
# <dir>/blocksim/<simulator>, then the run script: <block_run> <arg>... with QB_FPGA_BENCH = the runner <...>/bench and
# QB_FPGA_OUT = <...>/work (the script makes the stimulus there and runs the bench only through the runner), its stdout + stderr in
# <...>/run.log.  PASS = the script's exit status 0, at least one simulator run and every one with exit status 0 (the runner's
# QB_FPGA_BENCH_EXIT lines), the bench's netlist-mode PASS line (BLOCK_PASS) in sim.log (the simulator output, not the script's)
# and the netlist still that of its record.  Then <dir>/<name>_blocksim.log (= sim.log) and its record <name>_blocksim.log.ok:
# the PASS line, key / part / period of route.dcp.src, out the log, in route.dcp and the netlist (check)
blocksim() {
    local d=$1 w=$1/blocksim/${QB_FPGA_SIM:-vcs} k=$1/route.dcp.src l rc=0; shift
    clean "$d" blocksim && block blocksim || return 1
    l=$(flist "$D_BTB") || return 1
    ! grep -q '^[DX] ' <<< "$l" || { echo "QB_FPGA_FAIL: $D_BTB: sources and -f only (no +define+, -x)"; return 1; }
    gls_netlist "$d" && gls_build "$d" "$w" "$D_BTOP" "$(defs "$d") QBT_GLS" $(awk '$1 == "S" { print $2 }' <<< "$l") || return 1
    QB_FPGA_BENCH=$w/bench QB_FPGA_OUT=$w/work "$D_BRUN" "$@" > run.log 2>&1 || rc=$?
    [ -f sim.log ] && grep -m 60 -E "^${D_BTAG%_TB}|MISMATCH|ERROR|Error|Fatal|^QB_FPGA_BENCH_EXIT" sim.log
    [ $rc = 0 ] || { echo "QB_FPGA_FAIL: $D_BRUN exit status $rc; $w/run.log ends:"; tail -n 5 run.log; return 1; }
    awk '$1 == "QB_FPGA_BENCH_EXIT" { n++; if ($2 != "0") b++ } END { exit !(n && !b) }' sim.log 2> /dev/null ||
        { echo "QB_FPGA_FAIL: no simulator run, or one with exit status non-zero, in $w/sim.log"; return 1; }
    grep -Eq "$BLOCK_PASS" sim.log || { echo "QB_FPGA_FAIL: no $D_BTAG GLS PASS line in $w/sim.log"; return 1; }
    cp sim.log "$d/$BL" && prov_same && dcp_ok "$d/route.dcp" && prov_ok "$d/$NL.src" "$d/$NL" "$d/route.dcp" &&
        prov_write "$d/$BL.ok" "$(rec "$k" part)" "$(rec "$k" period)" - "$(grep -E -m 1 "$BLOCK_PASS" "$d/$BL")" \
            "$d/$BL" -- "$d/route.dcp" "$d/$NL" || { rm -f "$d/$BL"; return 1; }
}
# synth <dir>: srcs.tcl of the tree, the synth step; on a pass <dir>/synth.dcp.src: key / part / period, out synth.dcp, in srcs.tcl
synth() {
    clean "$1" synth && prov_init && srcs "$1" && vivado_run "$1" synth && prov_same &&
        prov_write "$1/synth.dcp.src" "$QB_FPGA_PART" "$QB_FPGA_PERIOD" "$QB_FPGA_IO" "" "$1/synth.dcp" -- "$1/srcs.tcl"
}
# impl_gate <log>: the route checks of the impl log (QB_FPGA_* lines of flow.tcl, each required): route WNS / WHS >= 0,
# 0 unrouted (the OOC clock net apart), routing errors, DRC errors, latches, black boxes, route WPWS (pulse width) >= 0,
# check_timing no_clock, constant_clock, pulse_width_clock, unconstrained_internal_endpoints, loops, latch_loops, multiple_clock,
# generated_clocks, no_input_delay, no_output_delay, partial_output_delay (partial_input_delay is by design, clk.xdc: only listed;
# unexpandable_clocks: 0 when the report lists it, Vivado 2024.2 does not) -> QB_FPGA_IMPL_PASS | QB_FPGA_IMPL_FAIL <reasons>; status 0 on PASS only
impl_gate() {
    awk '$1 == "QB_FPGA_UNROUTED" { s["unrouted"] = $2 } $1 == "QB_FPGA_ROUTE_ERRS" { s["route_errs"] = $2 }
        $1 == "QB_FPGA_DRC_ERRS" { s["drc_errs"] = $2 }
        $2 == "route" && $1 ~ /^QB_FPGA_(LATCH|BBOX|WNS|WHS|WPWS)$/ { s[tolower(substr($1, 9))] = $3 }
        $1 == "QB_FPGA_CHECK_TIMING" && $2 == "route" { for (i = 3; i < NF; i += 2) s[$i] = $(i + 1) }
        END { n = split("unrouted route_errs drc_errs latch bbox no_clock constant_clock pulse_width_clock unconstrained_internal_endpoints loops latch_loops multiple_clock generated_clocks unexpandable_clocks no_input_delay no_output_delay partial_output_delay wns whs wpws", k, " ")
              for (i = 1; i <= n; i++)
                  if (k[i] == "unexpandable_clocks" && !(k[i] in s)) continue
                  else if (!(k[i] in s)) r = r " " k[i] "=missing"
                  else if (s[k[i]] !~ /^[-+]?[0-9]+(\.[0-9]*)?$/ || (i < n - 2 ? s[k[i]] != 0 : s[k[i]] < 0)) r = r " " k[i] "=" s[k[i]]
              print r == "" ? "QB_FPGA_IMPL_PASS" : "QB_FPGA_IMPL_FAIL" r; exit r != "" }' "$1"
}
# impl <dir>: the impl step of <dir>/synth.dcp (prov_ok of synth.dcp.src) and its gate (impl_gate, after all reports / QB_FPGA
# lines); on a PASS <dir>/route.dcp.src: key / part of synth.dcp.src / impl period, out route.dcp, in synth.dcp (power: dcp_ok)
impl() {
    local k=$1/synth.dcp.src
    clean "$1" impl && prov_ok "$k" "$1/synth.dcp" "$1/srcs.tcl" &&
        { [ "$(rec "$k" io)" = "$QB_FPGA_IO" ] || { echo "QB_FPGA_FAIL: QB_FPGA_IO $QB_FPGA_IO, synth.dcp was made with $(rec "$k" io)"; false; }; } && vivado_run "$1" impl && impl_gate "$1/impl.log" &&
        prov_same && prov_ok "$k" "$1/synth.dcp" && prov_write "$1/route.dcp.src" "$(rec "$k" part)" "$QB_FPGA_PERIOD" "$QB_FPGA_IO" "" "$1/route.dcp" -- "$1/synth.dcp"
}
# power_gate <power.log>: the SAIF-annotated power (QB_FPGA_POWER mode=saif of flow.tcl) has confidence High and >= 90 % of the
# design nets matched; the reason on stdout otherwise
power_gate() {
    awk '$1 == "QB_FPGA_POWER" && $2 == "mode=saif" { for (i = 3; i <= NF; i++) { split($i, a, "="); v[a[1]] = a[2] } f = 1 }
        END { split(v["matched"], m, "/")
              if (!f || m[2] <= 0 || m[1] !~ /^[0-9]+$/) { print "no SAIF power line with matched=a/b"; exit 1 }
              if (v["confidence"] != "High" || m[1] < 0.9 * m[2]) { printf "SAIF power confidence %s (High required), nets matched %s of %s (>= 90 %% required)\n", v["confidence"], m[1], m[2]; exit 1 } }' "$1"
}
# dcp_ok <dcp>: <dcp> is the route.dcp of a PASS impl (<dcp>.src) of the synth.dcp next to it (its synth.dcp.src)
dcp_ok() {
    local d; d=$(dirname "$(realpath -m "$1")")
    prov_ok "$1.src" "$1" "$d/synth.dcp" && prov_ok "$d/synth.dcp.src" "$d/synth.dcp" "$d/srcs.tcl" &&
        { [ "$(rec "$1.src" io)" = "$(rec "$d/synth.dcp.src" io)" ] || { echo "QB_FPGA_FAIL: $1 and its synth.dcp have other QB_FPGA_IO"; false; }; }
}
# power <dir> <dcp> <period> [<saif>]: (<dcp>, <saif> absolute: vivado_run cds into <dir>) dcp_ok, saif_ok + saif_prep, the power step
# (power_gate with a SAIF); a <saif> that is <dir>/power.saif, the output, is refused before anything is deleted; on a pass
# <dir>/power.src: key / part of <dcp>.src / <period>, out power.log and rpt/power_*, in <dcp> (and <saif>, power.saif)
power() {
    local d=$1 dcp=$2 p=$3 sa=${4:-} saif= strip=${QB_FPGA_SAIF_STRIP:-$D_SAIF} f o=()
    [ "$sa" != "$d/power.saif" ] || { echo "QB_FPGA_FAIL: the SAIF input $sa is the output power.saif of this step"; return 1; }
    clean "$d" power && chip power && dcp_ok "$dcp" || return 1
    if [ -n "$sa" ]; then saif=$d/power.saif; saif_ok "$sa" "$dcp" && saif_prep "$sa" "$strip" "$p" "$saif" || return 1; fi
    QB_FPGA_DCP=$dcp QB_FPGA_PERIOD=$p QB_FPGA_SAIF=$saif QB_FPGA_SAIF_STRIP=$strip vivado_run "$d" power ${saif:+power_gate} &&
        prov_same && dcp_ok "$dcp" > /dev/null || return 1
    for f in "$d"/rpt/power_*; do o+=("$f"); done
    prov_write "$d/power.src" "$(rec "$dcp.src" part)" "$p" - "" "$d/power.log" "${o[@]}" -- "$dcp" ${sa:+"$sa" "$saif"}
}
# check <dir>: prov_ok of every record <dir>/*.src and <dir>/*.ok (artifact: the record's name without the extension; power.src:
# power.log), every out file of a record (basename in <dir> or <dir>/rpt: e.g. all rpt/power_*) re-hashed, and each of its in
# entries whose basename is a file of <dir> (e.g. the route.dcp next to a power.src) has that file's md5; with sealed vectors
# (vec_on) also vec_rec of every SAIF record <dir>/*.saif.ok (its QB_FPGA_VECTORS lines)
check() {
    local r a n=0 k b m f
    for r in "$1"/*.src "$1"/*.ok; do
        [ -f "$r" ] || continue
        a=${r%.*}; [ "$a" = "$1/power" ] && a=$1/power.log
        prov_ok "$r" "$a" || return 1
        [ "$r" != "$1/$BL.ok" ] || head -1 "$r" | grep -Eq "$BLOCK_PASS" || { echo "QB_FPGA_FAIL: $r: no $D_BTAG GLS PASS line"; return 1; }
        case $D_VEC_SEAL/$r in 1/*.saif.ok) vec_rec "$r" || return 1 ;; esac
        while read -r k b m; do
            f=$1/$b; [ -f "$f" ] || f=$1/rpt/$b
            case $k in
            out) [ "$(md5 "$f")" = "$m" ] || { echo "QB_FPGA_FAIL: $b is not the out file of $r (other content or missing)"; return 1; } ;;
            in)  [ ! -f "$f" ] || [ "$(md5 "$f")" = "$m" ] || { echo "QB_FPGA_FAIL: $f is not the in file of $r"; return 1; } ;;
            esac
        done < "$r"
        echo "QB_FPGA_PROV_OK $r"; n=$((n + 1))
    done
    [ $n -gt 0 ] || { echo "QB_FPGA_FAIL: no provenance record in $1"; return 1; }
}
# vr <command>...: runs the command; when it fails its output is added to the reasons r of the calling verdict (dynamic scope)
vr() { local w; w=$("$@") || r+=" [$(tr '\n' ' ' <<< "$w")]"; }
# verdict <synth dir> <impl dir> <sim dir> <power dir>: QB_FPGA_VERDICT PASS, or FAIL <reasons> (status 1).  PASS needs all of:
#  - check of each dir (every record prov_ok, out / in files re-hashed)
#  - the synth.dcp of the impl dir and of the sim dir are that of the synth dir (md5), the route.dcp of the sim dir is that of the
#    impl dir (md5; dcp_ok and the netlist record of the sim dir hold), and one QB_FPGA_IO / period of the synth, impl
#    (route.dcp.src) and power (power.src) records
#  - the impl gate (impl_gate of impl.log) passes and route.dcp.src exists
#  - the SAIF record (<saif>.ok anywhere under the sim dir, whose SAIF is an in file of power.src; exactly one: two with that SAIF
#    content are refused) passes prov_ok, names the impl dir's route.dcp and the sim dir's netlist (md5), and has a GLS PASS line with
#    >= 3 images done (the bench refuses equal images and a SAIF run needs >= 3): the GLS / SAIF of the routed netlist, never of the synth
#  - power.src names the route.dcp of the impl dir (md5) and the SAIF; power.log is SAIF mode, confidence High, >= 90 % matched
#  - sealed vectors (vec_on): the SAIF record names its vector dirs and each still verifies with the run's seal (vec_rec; a record
#    without them fails); their QB_FPGA_VECTORS lines are printed before the verdict line
# so a power report of an older route (or synth, SAIF) fails by construction; every record must be of the selected design (its
# key), which needs a bench; the PASS line of a described design names its description
verdict() {
    local s i m p r= ms ri ok=() f l io
    [ $# = 4 ] || { echo "QB_FPGA_FAIL: verdict <synth dir> <impl dir> <sim dir> <power dir>"; return 1; }
    s=$(realpath -m "$1"); i=$(realpath -m "$2"); m=$(realpath -m "$3"); p=$(realpath -m "$4")
    vr chip verdict
    for f in "$s" "$i" "$m" "$p"; do vr check "$f"; done
    ms=$(md5 "$s/synth.dcp"); ri=$(md5 "$i/route.dcp"); [ -n "$ms" ] || r+=" [no $s/synth.dcp]"
    [ "$(md5 "$i/synth.dcp")" = "$ms" ] || r+=" [$i/synth.dcp is not that of $s]"
    [ "$(md5 "$m/synth.dcp")" = "$ms" ] || r+=" [$m/synth.dcp is not that of $s]"
    [ -f "$i/route.dcp.src" ] || r+=" [no $i/route.dcp.src]"
    [ -n "$ri" ] && [ "$(md5 "$m/route.dcp")" = "$ri" ] || r+=" [$m/route.dcp is not that of $i]"
    vr dcp_ok "$m/route.dcp"
    [ -f "$m/$NL.src" ] || r+=" [no $m/$NL.src]"
    vr impl_gate "$i/impl.log"
    io=$(rec "$s/synth.dcp.src" io)
    [ "$io" = "$(rec "$i/route.dcp.src" io)" ] || r+=" [io differs between synth.dcp.src and route.dcp.src]"
    [ "$(posnum io "$io" 1 2> /dev/null)" = "$io" ] || r+=" [io '$io' of synth.dcp.src is not a normalised number in (0, 1]]"
    [ "$(rec "$s/synth.dcp.src" period)" = "$(rec "$i/route.dcp.src" period)" ] && [ "$(rec "$i/route.dcp.src" period)" = "$(rec "$p/power.src" period)" ] ||
        r+=" [period differs between synth.dcp.src, route.dcp.src and power.src]"
    awk -v m="$ri" '$1 == "in" && $2 == "route.dcp" && $3 == m { e = 1 } END { exit !e }' "$p/power.src" 2> /dev/null ||
        r+=" [power.src is not of $i/route.dcp]"
    while read -r f; do      # the SAIF records whose SAIF power.src names
        awk 'NR == FNR { if ($1 == "in") h[$3] = 1; next } $1 == "out" && ($3 in h) { e = 1 } END { exit !e }' "$p/power.src" "$f" 2> /dev/null && ok+=("$f")
    done < <(find "$m" -type f -name '*.saif.ok' | sort)
    if [ ${#ok[@]} = 0 ]; then r+=" [power.src names no SAIF record under $m]"
    elif [ ${#ok[@]} -gt 1 ]; then r+=" [ambiguous: ${#ok[@]} SAIF records of the SAIF of power.src under $m: ${ok[*]}]"
    else
        f=${ok[0]}
        vr prov_ok "$f" "${f%.ok}" "$i/route.dcp" "$m/$NL"
        l=$(head -1 "$f")
        grep -Eq "$GLS_PASS" <<< "$l" && [ "$(awk '{ print $4 }' <<< "$l")" -ge 3 ] || r+=" [$f: no GLS PASS line with >= 3 distinct images]"
        if [ "$D_VEC_SEAL" = 1 ]; then l=$(vec_rec "$f") && echo "$l" || r+=" [$(tr '\n' ' ' <<< "$l")]"; fi
    fi
    vr power_gate "$p/power.log"
    [ -z "$r" ] && { echo "QB_FPGA_VERDICT PASS part $(rec "$s/synth.dcp.src" part) period $(rec "$s/synth.dcp.src" period) io $io${D_FILE:+ design $D_FILE}"; return 0; }
    echo "QB_FPGA_VERDICT FAIL io ${io:--}$r"; return 1
}
step=${1:-}; dir=${2:-}
[ "$step" != verdict ] || { verdict "${@:2}"; exit; }
[ "$step" != vecs ] || { vecs "${@:2}" || { echo "QB_FPGA_FAIL vecs"; exit 1; }; exit 0; }
[ -n "$dir" ] && dir=$(realpath -m "$dir") || { sed -n '2,17p' "$0"; exit 1; }
case $dir/ in "$QROOT/fpga/"*|"$QROOT/hw/"*) echo "QB_FPGA_FAIL: <dir> $dir inside the provenance files of $QROOT"; exit 1 ;; esac
for f in ${D_ROOTS[@]+"${D_ROOTS[@]}"}; do
    case $dir/ in "$f/"*) echo "QB_FPGA_FAIL: <dir> $dir inside the root $f of $D_FILE"; exit 1 ;; esac
done
mkdir -p "$dir" || exit 1
per=; sa=
case $step in synth) per=${4:-10} ;; impl) per=${3:?period} ;; power) : "${3:?dcp}"; per=${4:?period}; sa=${5:-} ;; esac
[ -z "$per" ] || per=$(period "$per") || exit 1
[ -z "$sa" ] || sa=$(realpath -m "$sa")
case $step in
srcs)  [ ! -e "$dir/synth.dcp.src" ] || { echo "QB_FPGA_FAIL: $dir/srcs.tcl belongs to $dir/synth.dcp.src"; false; } && srcs "$dir" ;;
synth) QB_FPGA_PART=${3:?part} QB_FPGA_PERIOD=$per synth "$dir" ;;
impl)  QB_FPGA_PERIOD=$per impl "$dir" ;;
power) power "$dir" "$(realpath -m "${3:?dcp}")" "$per" "$sa" ;;
rtlsim) shift 2; rtlsim "$dir" "$@" ;;
sim)   shift 2; sim "$dir" "$@" ;;
blocksim) shift 2; blocksim "$dir" "$@" ;;
check) check "$dir" ;;
vectors) shift 2; vectors "$dir" "$@" ;;
*)     sed -n '2,17p' "$0"; exit 1 ;;
esac || { echo "QB_FPGA_FAIL $step $dir"; exit 1; }
