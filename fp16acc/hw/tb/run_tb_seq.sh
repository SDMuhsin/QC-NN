#!/usr/bin/env bash
# Self-check of qf_seq (the sequencer) against the schedule model fp16acc.compile.schedule:
#   RTL (default):   fp16acc/hw/tb/run_tb_seq.sh CKPT [N] [seed]
#     Verilator 5.050 --binary build of ../rtl/qf_seq.f + tb_qf_seq.f (default GO_WAIT), then gen_seq.py (torch, CPU)
#     makes vec_real (the real 20-pass table of the network of CKPT, 2 images back to back) and vec_rand (N random
#     legal tables, default 40, seeded: resets, go pulses and table writes while busy, drawn wr_last / head_busy
#     timing), each one bench run.
#   Netlist (QB_FPGA_BENCH set: qc18bacc/fpga/run.sh blocksim with QB_FPGA_DESIGN=fp16acc/fpga/qf_seq.design):
#     fp16acc/hw/tb/run_tb_seq.sh VECDIR ...: no build, no Python; every VECDIR (pre-made, see below) is one run of
#     "$QB_FPGA_BENCH" +vec=VECDIR/seq.txt (the bench compiled with the routed netlist).  A VECDIR whose header
#     (wr_lat, go_wait) differs from the bench's +cfg line is refused; no VECDIR is a failure.
#     Pre-made vectors: QF_TB_WORK=<dir> fp16acc/hw/tb/run_tb_seq.sh CKPT keeps <dir>/vec_real (about 11 MB) and
#     <dir>/vec_rand (about 37 MB at N = 40), made with the WR_LAT of this tree's qf_mem_pkg and the default GO_WAIT.
#     Then: run.sh synth S <part> <ns>; run.sh impl S <ns>; run.sh blocksim S <dir>/vec_real <dir>/vec_rand.
# The bench's configuration comes from the compiled bench itself (+cfg: QF_SEQ_CFG line).  Work dir QB_FPGA_OUT
# (netlist mode) or QF_TB_WORK (kept), else a fresh mktemp directory under fp16acc/hw/tb, removed on exit.  Prints
# the generator lines and every bench run's QF_SEQ_STAT and "QF_SEQ_TB ... PASS|FAIL" lines; exit status non-zero
# unless every run passes.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}

# cfg <bench command>...: "<wr_lat> <go_wait>" of the compiled bench
cfg() {
    local c
    c=$("$@" +cfg 2>&1) || { echo "QF_SEQ_TB the bench +cfg exit status non-zero" >&2; return 1; }
    c=$(sed -n 's/^QF_SEQ_CFG wr_lat \([0-9]*\) go_wait \([0-9]*\)$/\1 \2/p' <<< "$c")
    [ -n "$c" ] || { echo "QF_SEQ_TB no QF_SEQ_CFG line from the bench" >&2; return 1; }
    echo "$c"
}

# run <vector dir> <log> <bench command>...: the bench on <vector dir>/seq.txt; its exit status
run() {
    local v=$1 l=$2 rc=0; shift 2
    [ -s "$v/seq.txt" ] || { echo "QF_SEQ_TB $v: no seq.txt"; return 1; }
    "$@" +vec="$v/seq.txt" > "$l" 2>&1 || rc=$?
    grep -m 20 -E 'QF_SEQ_TB|QF_SEQ_STAT|MISMATCH|Error|error' "$l" || true
    return $rc
}

bad=0
if [ -n "${QB_FPGA_BENCH:-}" ]; then
    [ $# -ge 1 ] || { echo "QF_SEQ_TB netlist mode: no VECDIR given"; exit 1; }
    d=${QB_FPGA_OUT:?QB_FPGA_OUT}; mkdir -p "$d"
    c=$(cfg "$QB_FPGA_BENCH"); read -r wl gw <<< "$c"
    i=0
    for v in "$@"; do
        h=$(head -n 1 "$v/seq.txt" 2> /dev/null | cut -d' ' -f1-3)
        if [ "$h" != "QF_SEQ_VEC $wl $gw" ]; then
            echo "QF_SEQ_TB $v: header '$h', bench wr_lat $wl go_wait $gw: refused"; bad=$((bad + 1))
        else
            run "$v" "$d/sim_v$i.log" "$QB_FPGA_BENCH" || bad=$((bad + 1))
        fi
        i=$((i + 1))
    done
    [ $bad = 0 ]
    exit
fi

[ $# -ge 1 ] && [ $# -le 3 ] && [ -f "$1" ] || { echo "QF_SEQ_TB usage: run_tb_seq.sh CKPT [N] [seed] (CKPT a file)"; exit 1; }
ckpt=$1 n=${2:-40} seed=${3:-1}
if [ -n "${QF_TB_WORK:-}" ]; then
    d=$QF_TB_WORK; mkdir -p "$d"
else
    d=$(mktemp -d "$HERE/work.XXXXXX"); trap 'rm -rf "$d"' EXIT
fi
. "$HERE/flist.sh"
l=$(flist "$HERE/../rtl/qf_seq.f" && flist "$HERE/tb_qf_seq.f")
mapfile -t srcs < <(awk '!s[$0]++' <<< "$l")
"$VL" --binary -j 8 -Wno-fatal -Werror-USERFATAL --Mdir "$d/obj" -o sim --top-module tb_qf_seq "${srcs[@]}" > "$d/build.log" 2>&1 ||
    { tail -n 20 "$d/build.log"; exit 1; }
c=$(cfg "$d/obj/sim"); read -r wl gw <<< "$c"
python3 -I "$HERE/gen_seq.py" --wr-lat "$wl" --go-wait "$gw" --ckpt "$ckpt" --seed "$seed" --out "$d/vec_real"
run "$d/vec_real" "$d/sim_real.log" "$d/obj/sim" || bad=$((bad + 1))
python3 -I "$HERE/gen_seq.py" --wr-lat "$wl" --go-wait "$gw" --tables "$n" --seed "$seed" --out "$d/vec_rand"
run "$d/vec_rand" "$d/sim_rand.log" "$d/obj/sim" || bad=$((bad + 1))
[ $bad = 0 ]
