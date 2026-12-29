#!/bin/bash
# One status line per run (from the run's status.txt and runner.log on the build host):   status.sh NN:RUN [NN:RUN ...]
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/tau.sh"
for x in "$@"; do
    h=${x%%:*} r=${x#*:}
    D=$TAU_ROOT/$r
    echo "== tau$h $r: $(tssh "$h" "grep -E '^(step|state|verdict|wns|whs|unrouted|w35_447|hardblock_warn|clb_pct|updated) ' $D/status.txt | tr '\n' ' '; tail -n 1 $D/runner.log; \
        echo; echo vivado \$(pgrep -c vivado) mem_avail_GB \$(awk '/MemAvailable/{print int(\$2/1048576)}' /proc/meminfo)")"
done
