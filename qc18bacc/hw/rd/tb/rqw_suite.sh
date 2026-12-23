#!/usr/bin/env bash
# Wide requant lane suite: the nominal bench on the E6 seeds given, then every seeded fault (the bench must FAIL on each):
#   qc18bacc/hw/rd/tb/rqw_suite.sh <best.pt> [<best.pt> ...]       exit status 0 = every nominal run PASS and every mutant FAIL
# Mutants (defines of the RTL): CARRY (DSP cascade carry dropped), RND (round-half-up bit), SAT (19-b clamp), SGN (channel sign dropped), RES (residual add),
# CMP (compare against a truncated threshold), U8 (u8 mode clamp).  Environment: as run_rqw.sh.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
rc=0
i=0
for CK in "$@"; do
    "$HERE/run_rqw.sh" "$CK" "s$i" "$((i + 1))" || { echo "FAIL nominal $CK"; rc=1; }
    i=$((i + 1))
done
for M in CARRY RND SAT SGN RES CMP U8; do
    if RQW_DEFS="-DRQW_MUT_$M" "$HERE/run_rqw.sh" "$1" s0 1 > /dev/null; then echo "mutant $M did not fail"; rc=1; else echo "FAIL (expected) mutant $M"; fi
done
exit $rc
