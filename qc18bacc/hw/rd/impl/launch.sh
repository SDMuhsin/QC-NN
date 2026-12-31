#!/bin/bash
# Ships committed code to build hosts and starts detached implementation runs (impl/run.sh -> impl/flow.tcl), or resumes them.
#   new:     launch.sh -c COMMIT -r RUN -H HOSTS -t TOP -f "PATTERNS" -x "XDC" [-m ooc|default] [-F FOCUS] [-S SAIF:STRIP] [-j JOBS]
#                      [-a "DIRS"] [-g LOCAL_FILE]... [-o REPO_PATH]... [-p PERIOD_NS] [-X STEP] [-T TRIES] [-y]
#   reports: launch.sh -c COMMIT -r RUN -H NN:STRATEGY -D DCP [-F FOCUS] [-S SAIF:STRIP] [-g ..] [-o ..]   (reports + power from a routed dcp
#                      on that host, e.g. $TAU_ROOT/<run>/postroute.dcp; no implementation step)
#   reroute: launch.sh ... -D DCP -E   (as reports, after step postroute = reroute: route_design + post-route phys_opt; impl/reroute.sh)
#   resume:  launch.sh -R -r RUN -H NN [-X STEP] [-T TRIES]   (relaunches the runner on an existing run dir: it continues from the newest valid checkpoint)
# HOSTS = NN:STRATEGY[,NN:STRATEGY...] (strategy = impl/strat/<name>.tcl); with more than one entry each run is RUN_<strategy>.
# The package = `git archive COMMIT DIRS` (default qc18bacc/hw/rd) under src/, plus generated inputs (-g, shipped as gen/<name>) and VERSION
# (commit, md5 of every generated / overlay file).  -o REPO_PATH overlays a working-tree file that is not committed yet: marked UNCOMMITTED in
# VERSION (development only).  PATTERNS / XDC paths: repo-relative or gen/<name>.  FOCUS = cell pattern of the in-design worst-200 report
# (e.g. */u_eng/*).  -X STEP: the session ends after STEP.  -T TRIES: Vivado sessions per runner start (run.sh RD_TRIES, default 3).
# -p PERIOD_NS: clock period for xdc files that read ::RD_PERIOD (impl/chip_ooc.xdc; default 7.000 there), in run.cfg, VERSION and status.
# Host checks: MemAvailable >= 16 GB and /tmp free >= 15 GB unless -y.  Account, hosts, paths: site.cfg.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/tau.sh"
REPO=$(git -C "$HERE" rev-parse --show-toplevel)
STOP= TRIES=3 COMMIT= RUN= HOSTS= TOP=- FILES= XDC= MODE=ooc FOCUS= SAIF= JOBS=8 DIRS=qc18bacc/hw/rd FORCE=0 RESUME=0 DCP= PERIOD= REROUTE=0
GENS=() OVL=()
usage() { sed -n 2,16p "$0"; exit 2; }
while getopts "c:r:H:t:f:x:m:F:S:j:a:g:o:p:X:T:D:yRE" o; do
    case $o in
        c) COMMIT=$OPTARG ;; r) RUN=$OPTARG ;; H) HOSTS=$OPTARG ;; t) TOP=$OPTARG ;; f) FILES=$OPTARG ;; x) XDC=$OPTARG ;; m) MODE=$OPTARG ;;
        F) FOCUS=$OPTARG ;; S) SAIF=$OPTARG ;; j) JOBS=$OPTARG ;; a) DIRS=$OPTARG ;; g) GENS+=("$OPTARG") ;; o) OVL+=("$OPTARG") ;; p) PERIOD=$OPTARG ;;
        X) STOP=$OPTARG ;; T) TRIES=$OPTARG ;; D) DCP=$OPTARG ;; y) FORCE=1 ;; R) RESUME=1 ;; E) REROUTE=1 ;; *) usage ;;
    esac
done
[ -n "$RUN" ] && [ -n "$HOSTS" ] || usage
if [ -n "$PERIOD" ] && ! [[ $PERIOD =~ ^[0-9]+(\.[0-9]+)?$ ]]; then echo "-p $PERIOD: give the clock period in ns, e.g. 6.300"; exit 2; fi
start() {   # host, run dir: detached runner
    tssh "$1" "cd $2 && (RD_STOP_AFTER=$STOP RD_TRIES=$TRIES setsid nohup bash src/qc18bacc/hw/rd/impl/run.sh $2 >> runner.out 2>&1 < /dev/null &); sleep 5; tail -n 2 $2/runner.log" \
        || echo "tau$1: ssh returned $? (the runner may still be up: status.sh)"
}
if [ $RESUME = 1 ]; then
    D=$TAU_ROOT/$RUN
    tssh "$HOSTS" "test -d $D/done" || { echo "no run dir $D on tau$HOSTS"; exit 1; }
    start "$HOSTS" "$D"
    exit 0
fi
[ -n "$COMMIT" ] || usage
if [ -z "$DCP" ]; then [ "$TOP" != - ] && [ -n "$FILES" ] && [ -n "$XDC" ] || usage; fi
if [ $REROUTE = 1 ] && [ -z "$DCP" ]; then echo "-E needs -D DCP"; exit 2; fi
HASH=$(git -C "$REPO" rev-parse --verify "$COMMIT^{commit}")
STRIP=; if [ -n "$SAIF" ]; then STRIP=${SAIF#*:}; fi
HL=(${HOSTS//,/ })
for hs in "${HL[@]}"; do
    h=${hs%%:*}; s=${hs#*:}
    sf=qc18bacc/hw/rd/impl/strat/$s.tcl
    if [ "$s" = "$hs" ] || { [ -z "$(git -C "$REPO" ls-tree "$HASH" "$sf")" ] && ! printf '%s\n' "${OVL[@]}" | grep -qx "$sf"; }; then
        echo "host entry $hs: give NN:STRATEGY with impl/strat/<STRATEGY>.tcl in the package"; exit 2
    fi
    if [ -n "$DCP" ]; then tssh "$h" "test -s '$DCP'" || { echo "tau$h: no checkpoint $DCP"; exit 1; }; fi
    R=$RUN
    if [ ${#HL[@]} -gt 1 ]; then R=${RUN}_$s; fi
    P=$LOCAL_ROOT/$R/launch
    mkdir -p "$P/gen"
    git -C "$REPO" archive --format=tar --prefix=src/ -o "$P/pkg.tar" "$HASH" $DIRS
    {
        echo "commit $HASH run $R strategy $s top $TOP mode $MODE ($(git -C "$REPO" log -1 --format=%s "$HASH" | cut -c1-80))"
        echo "launched $(date -u '+%F %T') UTC from $(hostname)"
        if [ -n "$DCP" ]; then if [ $REROUTE = 1 ]; then echo "reroute + reports from $DCP"; else echo "reports only from $DCP"; fi; fi
        if [ $REROUTE = 1 ]; then echo "source run VERSION: $(tssh "$h" "head -n 1 '${DCP%/*}/VERSION'" || echo MISSING)"; fi
        if [ -n "$PERIOD" ]; then echo "clock period $PERIOD ns (-p)"; fi
        for g in "${GENS[@]}"; do echo "gen/$(basename "$g") md5 $(md5sum "$g" | cut -c1-32)"; done
        for v in "${OVL[@]}"; do echo "UNCOMMITTED overlay $v md5 $(md5sum "$REPO/$v" | cut -c1-32)"; done
    } > "$P/VERSION"
    for g in "${GENS[@]}"; do cp "$g" "$P/gen/"; done
    if [ ${#OVL[@]} -gt 0 ]; then tar -rf "$P/pkg.tar" --owner=0 --group=0 --transform 's,^,src/,' -C "$REPO" "${OVL[@]}"; fi
    if [ ${#GENS[@]} -gt 0 ]; then tar -rf "$P/pkg.tar" --owner=0 --group=0 -C "$P" gen; fi
    {
        echo "set CFG(top) {$TOP}"
        echo "set CFG(part) {xcvu23p-vsva1365-2-e}"
        echo "set CFG(files) {$FILES}"
        echo "set CFG(xdc) {$XDC}"
        echo "set CFG(mode) {$MODE}"
        echo "set CFG(strategy) {$s}"
        echo "set CFG(jobs) {$JOBS}"
        echo "set CFG(focus) {$FOCUS}"
        echo "set CFG(saif) {${SAIF%%:*}}"
        echo "set CFG(saif_strip) {$STRIP}"
        echo "set CFG(from_dcp) {$DCP}"
        echo "set CFG(period) {$PERIOD}"
        if [ $REROUTE = 1 ]; then echo "set CFG(reroute) {1}"; fi
    } > "$P/run.cfg"
    D=$TAU_ROOT/$R
    chk=$(tssh "$h" "awk '/MemAvailable/{print int(\$2/1048576)}' /proc/meminfo; df -BG --output=avail /tmp | tail -1 | tr -dc 0-9; echo; pgrep -c vivado || true")
    set -- $chk; mem=$1 disk=$2 nviv=$3
    echo "tau$h: MemAvailable ${mem} GB, /tmp free ${disk} GB, vivado processes ${nviv}"
    if [ $FORCE = 0 ] && { [ "$mem" -lt 16 ] || [ "$disk" -lt 15 ]; }; then echo "tau$h: not enough memory / disk (use -y to override)"; exit 1; fi
    tssh "$h" "mkdir -p $TAU_ROOT && mkdir $D" || { echo "tau$h: $D exists or cannot be created (new run name, or -R to resume)"; exit 1; }
    tput "$h" "$D/" "$P/pkg.tar" "$P/VERSION" "$P/run.cfg"
    tssh "$h" "cd $D && tar xf pkg.tar"
    start "$h" "$D"
    echo "LAUNCHED tau$h:$D ($s, commit ${HASH:0:7})"
done
