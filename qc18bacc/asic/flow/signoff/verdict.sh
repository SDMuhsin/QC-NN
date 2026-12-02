#!/usr/bin/env bash
# One machine verdict of a block run (R92): every sign-off gate re-read from the run's own files, nothing re-run.
#   qc18bacc/asic/flow/signoff/verdict.sh [-g <gate,...>] -b <blk> <run dir> <top>   top: the block top cell (common/block.sh
#   BLK_TOP; R113: required, before it defaulted to the first out/*_pg.v of the run dir, whichever block that was)
#   -g: the block's opt-in gates (common/block.sh BLK_GATES; signoff/verdict.py OPT_IN: the column's act_noise,
#   abstract_abutment; the act source's act_contract), checked also whenever the run has their evidence
#   -b: the block (blocks/<blk>; R106): its committed flow knob defaults (common/env.sh qb_committed_knobs) are what the
#   run's Calibre deck edits / add-ons must be, its LVS source is calibre/<blk>_src.spi
# Output: one "GATE <name> <corner|-> PASS|FAIL|MISSING <evidence>" line per gate, a VERDICT line naming the gates that
# did not pass, and the last line "SIGNOFF <top> PASS|FAIL"; exit status 0 only on PASS.  Gates (signoff/verdict.py): per
# sign-off corner (common/env.sh qb_corners) the PrimeTime log evidence (qb_pt -check), the sign-off limits in force
# (= common/limits.txt, R99), every QB_PT_SIGNOFF count (setup,
# hold, recovery, removal, max transition, max capacitance, clock max transition, min pulse width, min period, coverage
# with the unclocked inputs, R109;
# noise on the block's noise state with its driver-model counts; opt-in: the column's act load pins, the act source's
# act[b] driver, driver input slews and wire against column 0's act-input record (act_contract, R138); a key outside these fails,
# R107), the chip top's clock latency
# file (= the session's QB_PT_LAT line), the annotation split, the dont_use gate, the ETM (log, files, etmcheck) and the
# freshness chain netlist -> fill DEF -> SPEF -> PT -> ETM (file times, fresh_*; and by content, md5_pt / md5_etm: the md5
# each step recorded of what it read and wrote, common/block.sh blk_chain, R113); for the block the ICC2 gate lines of summary.txt (dont_use: the
# latest line of each label out/ was built through, R109; PG connectivity of route and the ECO label of out/, R109;
# floorplan tracks, place / cts / route legality and that of the ECO round of the label of out/ (R107), route gate, last ECO round's gate, ECO names and loads of every round of out/'s chain (R117) up to
# the label of out/, which must be complete [no unfinished label], abstract and its label [= the label of out/]; opt-in: the column's act / act_o abutment),
# Calibre LVS + its ERC (calibre/erc_allow.txt) / DRC (with the block deck's QB_ gate rules) / antenna (calibre/cal.sh check) and
# the chain GDS -> fill -> Calibre reports (file times; by content md5_fill / md5_extract / md5_lvs / md5_drc / md5_ant,
# R113; the abstract LEF from the DEF of the label of out/: md5_abstract, R114), the completion order of the ICC2 steps
# of the label chain of out/ (step_order, R113; + outputs < abstract, R114); per Calibre mode the deck edits applied (= the block's committed defaults; their
# results in the deck copy, calibre/cal.sh check deck, R109) and
# the layout read, the LVS source and the netlist it was built from (R106); the port gate re-run on out/ (portcheck, R122).
# R115: Calibre's own exit status of the LVS /
# DRC / antenna runs (cal_<mode>.time) in their gates, abstract_lef one signal PIN per signal port, and flow_snapshot:
# the BLK_KNOBS line of summary.txt of every step that produced a current artefact (R118; README "Sign-off scope") names
# this verdict's flow root and (R117) the block's committed knob values, no recovery knob; snapshot_integrity (R130): that
# flow's snapshot as deployed, its MANIFEST.md5 and site / kit manifest now (common/env.sh qb_snapshot_check).  A gate whose evidence a run never produced
# is MISSING (it fails too).
# The step driver calls it last; the result table of the paper is made from its GATE lines.
set -u
here=$(cd "$(dirname "$0")" && pwd); . "$here/../common/env.sh"
g=(); if [ "${1:-}" = -g ]; then g=(-g "${2?-g <gate,...>}"); shift 2; fi
[ "${1:-}" = -b ] && [[ ${2:-} =~ ^[A-Za-z0-9_]+$ ]] || { echo "QB_FAIL verdict: usage verdict.sh [-g <gate,...>] -b <blk> <run dir> <top>"; echo "SIGNOFF ? FAIL"; exit 1; }
b=$2; shift 2
d=$(cd "${1:?run dir}" && pwd) || exit 1
top=${2:-}
[[ $top =~ ^[A-Za-z0-9_]+$ ]] || { echo "QB_FAIL verdict: usage verdict.sh [-g <gate,...>] -b <blk> <run dir> <top> (top: a cell name)"; echo "SIGNOFF ? FAIL"; exit 1; }
cs=$(qb_corners) || { echo "SIGNOFF $top FAIL"; exit 1; }
k=$(qb_committed_knobs "$b" verdict) || { echo "QB_FAIL verdict: no committed knob defaults of block $b (blocks/$b/run.sh knobs)"; echo "SIGNOFF $top FAIL"; exit 1; }
exec "$PY" -I "$here/verdict.py" "$d" "$top" "$QBF" -b "$b" -k "$k" ${g[@]+"${g[@]}"} $cs
