#!/bin/bash
# Runner of one implementation run on the build host (started detached by launch.sh: setsid nohup, survives the ssh session):
#   bash src/qc18bacc/hw/rd/impl/run.sh <run dir>
# Calls the resumable flow (flow.tcl) until every step marker exists; a Vivado crash / OOM / kill is retried from the newest checkpoint, at most
# RD_TRIES (3) attempts, and stops early when an attempt finishes no new step.  A second runner on the same dir refuses to start (runner.pid).
# After the flow: worst-path family binning (fam.py) of rpt/paths200.rpt and rpt/focus200.rpt.
set -u
RUN=$(cd "$1" && pwd) || exit 1
cd "$RUN" || exit 1
IMPL=$RUN/src/qc18bacc/hw/rd/impl
if [ -f runner.pid ] && ps -p "$(cat runner.pid)" -o cmd= | grep -q run.sh; then echo "runner $(cat runner.pid) already active"; exit 1; fi
echo $$ > runner.pid
. "$IMPL/site.cfg"
set +u; source "$VIVADO_SETTINGS"; set -u
export XILINXD_LICENSE_FILE
log() { echo "$(date '+%F %T') $*" >> runner.log; }
ndone() { if [ -d done ]; then ls done | wc -l; else echo 0; fi; }
TRIES=${RD_TRIES:-3}
a=$(ls | grep -c "^viv_a.*\.log$")
for t in $(seq 1 "$TRIES"); do
    a=$((a + 1))
    before=$(ndone)
    log "attempt $a start (markers $before)"
    vivado -mode batch -nojournal -log "viv_a$a.log" -source "$IMPL/flow.tcl" -tclargs "$RUN" > "viv_a$a.out" 2>&1 &
    log "attempt $a vivado pid $!"
    wait $!
    rc=$?
    log "attempt $a exit $rc (markers $(ndone))"
    if [ -f done/power ]; then break; fi
    if [ -n "${RD_STOP_AFTER:-}" ] && [ -f "done/$RD_STOP_AFTER" ]; then log "stopped after $RD_STOP_AFTER"; break; fi
    if [ "$(ndone)" -le "$before" ]; then log "no progress in attempt $a: stop"; echo "runner stopped: attempt $a exit $rc without progress (see viv_a$a.log)" >> status.txt; break; fi
done
for r in paths200 focus200; do
    [ -f rpt/$r.rpt ] && python3 "$IMPL/fam.py" rpt/$r.rpt > rpt/fam_$r.txt 2>&1
done
log "runner end"
