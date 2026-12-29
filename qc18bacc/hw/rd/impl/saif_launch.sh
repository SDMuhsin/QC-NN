#!/bin/bash
# Local: SAIF power of a routed chip on a build host, two steps.
#   1. saif_launch.sh -c COMMIT -r RUN -H NN -v LOCAL_VECDIR (-d HOST_DCP | -L LOCAL_DCP) [-o REPO_PATH[=LOCAL_FILE]]... [-s "SAIF_ARGS"]
#      new run dir TAU_ROOT/RUN: VERSION (commit, md5 of vectors / dcp / overlays), src/ (git archive COMMIT qc18bacc/hw/rd + overlays), vec/
#      (the gen_chip.py vector dir), postroute.dcp with -L (else -d names the dcp on the host); starts impl/saif.sh detached (SAIF_ARGS
#      to it, e.g. "-k 8 -n 8").  Watch TAU_ROOT/RUN/saif_status.txt until RD_SAIF PASS / FAIL.
#   2. saif_launch.sh -P -r RUN -H NN [-o REPO_PATH]...   after RD_SAIF PASS: fetches win.saif + win.saif.xnets to LOCAL_ROOT/RUN/ and starts the
#      reports + power run RUN_pwr on the same host and dcp with the same commit (launch.sh -D ... -S gen/win.saif:tb_chip/dut).
# -o overlays a file that is not committed yet (UNCOMMITTED in VERSION; LOCAL_FILE default: the working-tree file; development only).
# RD_REPO: the repo when this script runs from outside it.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=${RD_REPO:-$(git -C "$HERE" rev-parse --show-toplevel)}
. "$REPO/qc18bacc/hw/rd/impl/tau.sh"
COMMIT= RUN= H= VEC= DCP= LDCP= SARGS= POWER=0 OVL=()
usage() { sed -n 2,11p "$0"; exit 2; }
while getopts "c:r:H:v:d:L:o:s:P" o; do
    case $o in c) COMMIT=$OPTARG ;; r) RUN=$OPTARG ;; H) H=$OPTARG ;; v) VEC=$OPTARG ;; d) DCP=$OPTARG ;; L) LDCP=$OPTARG ;; o) OVL+=("$OPTARG") ;;
               s) SARGS=$OPTARG ;; P) POWER=1 ;; *) usage ;; esac
done
[ -n "$RUN" ] && [ -n "$H" ] || usage
D=$TAU_ROOT/$RUN
P=$LOCAL_ROOT/$RUN
if [ $POWER = 1 ]; then
    st=$(tssh "$H" "cat $D/saif_status.txt; head -1 $D/VERSION")
    grep -q '^[0-9-]* [0-9:]* RD_SAIF PASS ' <<< "$st" || { echo "tau$H: $D has no RD_SAIF PASS"; exit 1; }
    DCP=$(sed -n 's/^[0-9-]* [0-9:]* start dcp \([^ ]*\) .*/\1/p' <<< "$st" | tail -1)
    COMMIT=$(sed -n 's/^commit \([0-9a-f]*\) .*/\1/p' <<< "$st")
    mkdir -p "$P"
    tget "$H" "$D/win.saif" "$P/" -z && tget "$H" "$D/win.saif.xnets" "$P/" -z
    ov=(); for v in "${OVL[@]}"; do ov+=(-o "$v"); done
    exec bash "$REPO/qc18bacc/hw/rd/impl/launch.sh" -c "$COMMIT" -r "${RUN}_pwr" -H "$H:dflt" -D "$DCP" -S gen/win.saif:tb_chip/dut \
        -g "$P/win.saif" -g "$P/win.saif.xnets" "${ov[@]}"
fi
[ -n "$COMMIT" ] && [ -f "$VEC/meta.txt" ] && { [ -n "$DCP" ] || [ -f "$LDCP" ]; } || usage
HASH=$(git -C "$REPO" rev-parse --verify "$COMMIT^{commit}")
mkdir -p "$P/launch/ovl"
P=$P/launch
git -C "$REPO" archive --format=tar --prefix=src/ -o "$P/pkg.tar" "$HASH" qc18bacc/hw/rd
{
    echo "commit $HASH run $RUN saif ($(git -C "$REPO" log -1 --format=%s "$HASH" | cut -c1-80))"
    echo "launched $(date -u '+%F %T') UTC from $(hostname); saif.sh args: $SARGS"
    echo "vectors $(cat "$VEC/meta.txt") md5 meta/pg/px/cls/rd_cfg $(cd "$VEC" && cat meta.txt pg.mem px.mem cls.txt rd_cfg.sv | md5sum | cut -c1-32)"
    if [ -n "$LDCP" ]; then echo "dcp $(basename "$LDCP") md5 $(md5sum "$LDCP" | cut -c1-32)"; else echo "dcp $DCP (on host)"; fi
} > "$P/VERSION"
for v in "${OVL[@]}"; do
    rp=${v%%=*}; lf=$REPO/$rp; [ "$rp" = "$v" ] || lf=${v#*=}
    mkdir -p "$P/ovl/src/$(dirname "$rp")"; cp "$lf" "$P/ovl/src/$rp"
    echo "UNCOMMITTED overlay $rp md5 $(md5sum "$lf" | cut -c1-32)" >> "$P/VERSION"
done
if [ ${#OVL[@]} -gt 0 ]; then tar -rf "$P/pkg.tar" --owner=0 --group=0 -C "$P/ovl" src; fi
tar -czf "$P/vec.tgz" --transform 's,^\.,vec,' -C "$VEC" .
tssh "$H" "mkdir -p $TAU_ROOT && mkdir $D" || { echo "tau$H: $D exists or cannot be created"; exit 1; }
tput "$H" "$D/" "$P/pkg.tar" "$P/VERSION" "$P/vec.tgz"
if [ -n "$LDCP" ]; then tput "$H" "$D/postroute.dcp" "$LDCP"; DCP=$D/postroute.dcp; fi
tssh "$H" "cd $D && tar xf pkg.tar && tar xzf vec.tgz && (setsid nohup bash src/qc18bacc/hw/rd/impl/saif.sh -w $D -v $D/vec -d $DCP $SARGS >> saif.out 2>&1 < /dev/null &); sleep 5; tail -n 2 saif_status.txt"
echo "LAUNCHED tau$H:$D (commit ${HASH:0:7})"
