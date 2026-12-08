# Shared part of the block bench scripts run_tb_lane.sh, run_tb_maps.sh and run_tb_head.sh (sourced: functions
# only).  Contract of the bench of block <t> (QF_LANE, QF_MAPS, QF_HEAD):
#   +cfg       prints one line "<t>_CFG <key> <value> ..." (the latencies / sizes compiled into it) and stops;
#   +vec=<d>   runs the vectors of directory <d>; last line "<t>_TB [GLS ]vectors <N> checks <M> err <E> PASS|FAIL",
#              exit status non-zero on FAIL.
# A vector directory holds the generator's files and cfg.txt, the "<t>_CFG ..." line the generator assumed; it is run
# only if cfg.txt equals the bench's +cfg line (qf_vec_run), in RTL mode and in netlist mode alike.
QF_HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
QF_VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}

# qf_work: the work directory -> QF_D: QF_TB_WORK (kept) or else a fresh mktemp directory under fp16acc/hw/tb,
# removed on exit
qf_work() {
    if [ -n "${QF_TB_WORK:-}" ]; then
        QF_D=$QF_TB_WORK; mkdir -p "$QF_D"
    else
        QF_D=$(mktemp -d "$QF_HERE/work.XXXXXX"); trap 'rm -rf "$QF_D"' EXIT
    fi
}

. "$QF_HERE/flist.sh"

# qf_build <top> <work dir> <file list>...: Verilator --binary build of the lists' sources (flist) into
# <work dir>/obj/sim; a source whose file name an earlier list already gave is skipped (DUT list first, so QF_RTL
# replaces the RTL and the packages the bench list names)
qf_build() {
    local top=$1 w=$2 srcs=() all l; shift 2
    all=$(for l; do flist "$l" || exit 1; done) || { echo "qf_build: a file list failed"; return 1; }
    mapfile -t srcs < <(awk -F/ '!s[$NF]++' <<< "$all")
    "$QF_VL" --binary -j 8 -Wno-fatal -Werror-USERERROR -Werror-USERFATAL --Mdir "$w/obj" -o sim --top-module "$top" \
        "${srcs[@]}" > "$w/build.log" 2>&1 || { tail -n 20 "$w/build.log"; return 1; }
}

# qf_cfg <t> <bench command>...: the bench's "<t>_CFG ..." line on stdout
qf_cfg() {
    local t=$1 o; shift
    o=$("$@" +cfg 2>&1) || { echo "${t}_TB the bench +cfg exit status non-zero" >&2; return 1; }
    grep -m 1 "^${t}_CFG " <<< "$o" || { echo "${t}_TB no ${t}_CFG line from the bench" >&2; return 1; }
}

# qf_vec_run <t> <vector dir> <log> <bench command>...: refuses the directory unless its cfg.txt is the bench's +cfg
# line, then runs the bench on it (+vec=<absolute dir>, output in <log>) and prints its summary lines.  Exit status
# non-zero unless the bench exits 0 and its last line is a PASS line with at least one check.
qf_vec_run() {
    local t=$1 a=$2 l=$3 v c rc=0; shift 3
    v=$(realpath -e "$a" 2> /dev/null) && [ -d "$v" ] || { echo "${t}_TB no vector directory $a"; return 1; }
    c=$(qf_cfg "$t" "$@") || return 1
    [ -f "$v/cfg.txt" ] && [ "$(< "$v/cfg.txt")" = "$c" ] ||
        { echo "${t}_TB refused $v: cfg.txt '$(head -c 200 "$v/cfg.txt" 2> /dev/null)', bench '$c'"; return 1; }
    "$@" +vec="$v" > "$l" 2>&1 || rc=$?
    grep -m 20 -E "^${t}_TB|MISMATCH|Error|error" "$l" || true
    [ $rc = 0 ] || return $rc
    grep -q -E "^${t}_TB (GLS )?vectors [0-9]+ checks [1-9][0-9]* err 0 PASS$" "$l" ||
        { echo "${t}_TB no PASS line in $l"; return 1; }
}

# qf_netlist <t> <vector dir>...: netlist mode (QB_FPGA_BENCH = the runner of the bench compiled with the netlist,
# QB_FPGA_OUT = the work dir): qf_vec_run of each pre-made directory through the runner (logs QB_FPGA_OUT/sim_<i>.log);
# nothing is generated or built.  Exit status non-zero if no directory is given or any one fails.
qf_netlist() {
    local t=$1 v i=0 bad=0; shift
    [ $# -ge 1 ] || { echo "${t}_TB netlist mode: the arguments are one or more pre-made vector directories"; return 1; }
    mkdir -p "${QB_FPGA_OUT:?QB_FPGA_OUT}"
    for v; do
        i=$((i + 1))
        echo "${t}_RUN vectors $v"
        qf_vec_run "$t" "$v" "$QB_FPGA_OUT/sim_$i.log" "$QB_FPGA_BENCH" || bad=$((bad + 1))
    done
    [ $bad = 0 ]
}
