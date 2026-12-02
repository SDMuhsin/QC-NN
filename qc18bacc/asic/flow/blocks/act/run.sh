#!/usr/bin/env bash
# Act-supply block qb_act2_blk: the shared block driver (common/block.sh: steps, variables, ECO loop) with the act block's
# configuration (blocks/act/act.env + icc2.cfg; asic/flow/README.md).  On the build host:
#   qc18bacc/asic/flow/blocks/act/run.sh <pnr|eco|fill|calibre|post|views|signoff> <tag>     run dir $B/icc2/act/<tag>
# Input: synth/run.sh act ($B/syn/$ACT_SYN).  pnr's floorplan step first writes the pin-only abstract <run>/pins.lef
# (floorplan/edge_pins.py: act[b] facing column 0's act[b] of the reference abstract ACT_REFLEF, the rest west) and its
# floorplan pin DEF (floorplan/abstract_pins.py, as the column's; common/block.sh blk_pins).  PrimeTime:
# signoff/pt/act_blk.tcl; opt-in verdict gate act_contract (column 0's act-input assumptions, from the column run
# ACT_COLRUN's act-input record of each corner: a recorded input of the run, blk_inputs).
set -u
here=$(cd "$(dirname "$0")" && pwd); . "$here/../../common/env.sh"; . "$here/act.env"; . "$QBF/common/block.sh"
# the IO budget's DC knobs (blocks/act/io_budget.tcl qc_knobs_declare) are not flow knobs of P&R / sign-off: no override
[ -z "${QB7_DIN:-}${QB7_CIN:-}" ] || { echo "BLK_FAIL act: QB7_DIN / QB7_CIN in the environment (DC knobs of blocks/act/io_budget.tcl; P&R and sign-off use their committed defaults)"; exit 1; }
C=$QBF/signoff/calibre
BLK=act BLK_TOP=$ACT_TOP BLK_SYN=$ACT_SYN BLK_PERIOD=$ACT_PERIOD BLK_CFG=$here/icc2.cfg BLK_PT=$QBF/signoff/pt/act_blk.tcl
BLK_FILL_SED="-f $C/fill_blk.sed" BLK_ODPO_SED="-f $C/odpo_blk.sed" BLK_LVS_SED="-f $C/lvs_case.sed" BLK_DRC_SED="-f $C/drc_blk.sed"
BLK_GATES=act_contract                  # column 0's act-input assumptions (signoff/pt/act_blk.tcl)
# the inputs outside the snapshot, recorded by common/block.sh blk_inputs: the pin reference, column 0's act-input record
act_cs=$(qb_corners) || exit 1
BLK_INPUTS="reflef=$ACT_REFLEF$(for c in $act_cs; do printf ' colin_%s=%s' "$c" "$ACT_COLRUN/out/act_in_$c.txt"; done)"
export ACT_TOP ACT_DIE ACT_COLRUN QC_PNR_GUARD_HOLD QC_PNR_GUARD_TRAN   # read by icc2.cfg, io_budget.tcl, init.tcl qb_guard
blk_pre_pnr() {
    local n r; n=$(blk_input netlist) && r=$(blk_input reflef) || return 1
    "$PY" -I "$QBF/floorplan/edge_pins.py" "$n" "$ACT_TOP" $ACT_DIE $ACT_PINS "$d/pins.lef" "$r" act "$ACT_YOFF" &&
    "$PY" -I "$QBF/floorplan/abstract_pins.py" "$d/pins.lef" "$1"
}
blk_main "$@"
