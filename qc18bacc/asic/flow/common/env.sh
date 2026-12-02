# Sourced by every qc18bacc flow shell script (bash):
#   QBF   this flow (qc18bacc/asic/flow)          ROOT  repository root (flow/tsmc65 = the shared kit / DC / PT flow)
#   B     build root QC_BUILD [/tmp/$USER/qc18bacc/build]; ICC2 P&R runs in $B/icc2/<blk>/<tag>
#   TOOLS QC_TOOLS [/tmp/$USER/tools]; PY = its python3
#   qb_kit  sources flow/tsmc65 common/tool.sh (FLOW, qc_tool) and exports QC_KIT;  QC_PY = PY, QC_KL_PY = TOOLS/kl_py (exported)
#   qb_pt   PrimeTime run + error check;  qb_wait  wait for background jobs, non-zero if one failed;  qb_icc2  ICC2 step (flow/icc2) in a run dir
#   qb_corners  the sign-off corner names of the one corner table, flow/tsmc65/site/site.tcl (R68)
#   qb_kit_files  the kit files by role;  qb_snapshot_check  this flow snapshot (deploy.sh) and its kit as deployed, now (R130)
#   qb_knobs    the flow knobs in force (QB_KNOBS, R103; below) and the Python tools' identity (qb_tools_id, R109)
QBF=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd); ROOT=$(cd "$QBF/../../.." && pwd)
# (absolute, R117; round-17 finding: a relative QC_BUILD broke every path after qb_icc2's cd into the run dir)
export QC_BUILD=${QC_BUILD:-/tmp/$USER/qc18bacc/build}; [[ $QC_BUILD == /* ]] || QC_BUILD=$PWD/$QC_BUILD; B=$QC_BUILD
TOOLS=${QC_TOOLS:-/tmp/$USER/tools}; PY=$TOOLS/env/bin/python3
export QC_PY=$PY   # (the tools' Tcl runs flow Python through it: common/lib_cells.tcl qb_lib_tcq)
export QC_KL_PY=$TOOLS/kl_py   # (its klayout Python module: icc2/common.tcl qb_poly_table, R134)
# (The act chain hold budget QC_ACT_HOLD_HUB, R81, is a sign-off limit of common/limits.txt since R107, read by both
# ends of the act chain through common/act_chain.tcl; it was exported here, and only the column read it.)
# Hold slack margin of the sign-off ECO QC_ECO_HOLD_MARGIN (ns; R92): read by signoff/pt/drv_eco.tcl.
export QC_ECO_HOLD_MARGIN=${QC_ECO_HOLD_MARGIN:-0.005}
# DRV / noise fix guard-bands of the sign-off ECO (fraction of the limit; R92, PI decision): drv_eco.tcl qb_eco_guard.
export QC_ECO_DRV_MARGIN=${QC_ECO_DRV_MARGIN:-0.02}
export QC_ECO_NOISE_MARGIN=${QC_ECO_NOISE_MARGIN:-0.02}
# ECO loop rounds (common/block.sh blk_eco), ICC2 cores (icc2/common.tcl), PrimeTime DMSA ECO cores per scenario
# (signoff/pt/drv_eco.tcl): their one default (R103; each was a default of its reader); the regression block's .env
# sets its own QB_ICC2_CORES default (1, R110) before this file
export QC_ECO_ROUNDS=${QC_ECO_ROUNDS:-4} QB_ICC2_CORES=${QB_ICC2_CORES:-16} QB_ECO_CORES=${QB_ECO_CORES:-4}
# Flow knobs (R103): every environment setting a block step reads that changes what it does (the P&R guard-bands of the
# block .env, the ECO margins / rounds / modes above, pnr range, cores, ICC2 binary and label, LVS deck extras), the
# sign-off limits (common/limits.txt names) and any QC_EXTRA_DB_<corner>.  qb_knobs prints " <name>=<value in force>"
# for each (<unset> when not set); common/block.sh logs them as the BLK_KNOBS line of every step, and common/regress.sh
# check fails unless every step's equal the snapshot's committed defaults (run.sh knobs in an empty environment) and
# the reference's.  (Hunt round 8 on 5fdd167: these came from the environment and nothing checked them; a queue
# VAR=val word or a login-shell export changed the regression run unseen.)
# qb_knobs <name> ...: the caller's further knobs too (common/block.sh: the Calibre deck edits BLK_*_SED).  A value is
# printed as one word (qb_knob): the flow root as <flow>, blanks as ',' (R104: a run's line is compared across snapshots),
# an empty value as <unset> (R113; hunt round 14: an empty value was "<name>=" here and <unset> in signoff/calibre/cal.sh's
# deck edit record, so a block's empty BLK_*_SED failed the verdict's deck gate against its own committed defaults)
QB_KNOBS="QC_PNR_GUARD_HOLD QC_PNR_GUARD_TRAN QC_PNR_FROM QC_PNR_TO QC_ECO_ROUNDS QC_ECO_HOLD_MARGIN QC_ECO_DRV_MARGIN
    QC_ECO_NOISE_MARGIN QC_ECO_OVERRIDE_STOP QC_ECO_PT_ONLY QB_ICC2_CORES QB_ECO_CORES QB_ICC2_BIN QB_ICC2_LABEL
    QB36_LVS_EXTRA QB36_HCELL"
qb_knob() { local v=${!1:-<unset>}; v=${v//"$QBF"/<flow>}; printf '%s=%s' "$1" "${v//[[:space:]]/,}"; }   # qb_knob <name>: "<name>=<word>"
qb_knobs() {
    local k
    for k in $QB_KNOBS "$@" $(awk '{ sub(/#.*/, "") } NF { print $1 }' "$QBF/common/limits.txt") $(compgen -v QC_EXTRA_DB_); do
        printf ' %s' "$(qb_knob "$k")"
    done
    qb_tools_id
}
# The Python tools of the flow (R109; hunt round 12: QC_TOOLS was recorded nowhere, so a run on another tools tree looked
# the same): " QC_TOOLS=<path in force (TOOLS)> QB_TOOLS_PYTHON=<python version of its env> QB_TOOLS_KLAYOUT=<klayout
# module version of its kl_py>" (none when one does not run), on every BLK_KNOBS line, so in the regression reference
qb_tools_id() {
    local p k
    p=$("$PY" -I -c 'import platform; print(platform.python_version())' 2> /dev/null) || p=
    k=$(PYTHONPATH=$TOOLS/kl_py "$PY" -c 'import klayout.db as d; print(d.__version__)' 2> /dev/null) || k=
    printf ' QC_TOOLS=%s QB_TOOLS_PYTHON=%s QB_TOOLS_KLAYOUT=%s' "${TOOLS//[[:space:]]/,}" "${p:-none}" "${k:-none}"
}
# qb_committed_knobs <blk> <tag>: the BLK_KNOBS line of blocks/<blk>/run.sh knobs in an empty environment = the committed
# defaults of the block's flow knobs (common/regress.sh check; signoff/verdict.sh: the Calibre deck edit gates, R106)
qb_committed_knobs() { env -i HOME="$HOME" USER="$USER" PATH="$PATH" "$QBF/blocks/$1/run.sh" knobs "$2" 2>&1 | grep -m 1 '^BLK_KNOBS '; }
qb_kit() {
    . "$ROOT/flow/tsmc65/common/tool.sh"
    QC_KIT=$(tcsh -f -c "source $FLOW/site/site.csh >& /dev/null; printenv QC_KIT"); export QC_KIT
}
# qb_pt <log> <command ...>: qc_tool of a PrimeTime run in the current dir; one PT_ERRORS line; non-zero unless the tool
# exited 0 and neither the log nor its parasitics log (read_parasitics side process, e.g. SPFP-103) has an '^Error' line.
# The parasitics log is <log>_parasitics.log (QB_PT_PARA_LOG, set by signoff/pt/common.tcl qb_pt_spef as PT's
# parasitics_log_file; R75): one file per run, so PT runs sharing a dir (top corners in parallel) never overwrite each
# other's (R74 lost wcl_rcw's through the shared ./parasitics_command.log).
# SI gate (R64, signoff/pt/common.tcl qb_pt_spef): also non-zero on any XTALK-011 (SI on, no SI data) or a non-zero
# "Reduced coupling capacitances" count in the logs this run wrote: <log>, its parasitics log, and the DMSA scenario
# logs (out.log and parasitics logs in subdirs); PT prints the reduced line only when it grounds coupling, the
# kept count is "Annotated coupling capacitances" (logged).
# Sign-off gate (R67, signoff/pt/common.tcl qb_pt_si_checks; R68 col_blk.tcl: setup / hold / DRV): non-zero on any non-zero count of a QB_PT_SIGNOFF line of
# <log> (noise, min pulse width, min period violators), and on any count that is not an integer (qb_pt_signoff_fails, R109)
# but n/a with its QB_PT_NA reason line (R119, signoff/pt/common.tcl qb_pt_na: a check the design has none of).
# Positive evidence (R92; before, the gate only looked for bad lines, so a log that lacked them passed): non-zero also
# unless <log> has PrimeTime's completion line "Thank you for using pt_shell!" (a killed / crashed session has none; a
# script error ends the script with an '^Error' line) and no error in its "Diagnostics summary", the annotated coupling
# count of the run's parasitics logs is > 0 (a run that read no coupled SPEF timed nothing with SI), and the DMSA
# scenario logs (worker_errors: out.log and parasitics logs in subdirs) have no '^Error' line either (an error in a
# worker alone used to pass: only <log> and its own parasitics log were counted).
# The scenario logs are the session's own (R97; before, any out.log / parasitics log under the run dir newer than the
# session's start counted, so a later ECO round's workers added errors or coupling counts to an older session's
# evidence): only those in the DMSA work dir the session names in its log (QB_PT_WORKDIR line, signoff/pt/drv_eco.tcl;
# a session without one has no scenario logs).  That dir is the session's own (R119; round-19 finding: one work dir
# out/eco/work for every round, the logs taken by a window of file times, start = <log>.time's mtime - its elapsed
# time, which a copy or a touch moves): drv_eco.tcl makes a new one per session, so every scenario log in it is that
# session's, with no time window; a named dir that is gone is no evidence (worker_errors NA, evidence bad), nor (R121;
# round-20 finding: it counted 0 errors) one that holds no worker log (out.log / parasitics log).
# Errors of a command run under redirect (the report counts of signoff/pt/common.tcl) ARE counted, by diagnostics_errors:
# their message goes to the redirect variable / file, not the log, but PrimeTime's exit line "Diagnostics summary: N
# errors" counts them.  [M] R100: that line counted 9 errors against 4 visible '^Error' log lines, = get_message_info
# -error_count; [M] R104 tau14, a seeded report_timing -from <no such pin> + report_constraint without a design, both
# under redirect + catch: 0 '^Error' log lines, 2 in the redirect variables, error_count 2, "Diagnostics summary: 2
# errors" -> diagnostics_errors 1, evidence bad (the same script without them: diagnostics_errors 0).
# The PT_ERRORS line ends "signoff_fails N evidence ok|bad": evidence = everything but the QB_PT_SIGNOFF counts (and their
# presence, R117: below).
# qb_pt -check <log>: the same gate on the logs of a finished run, no tool run (signoff/verdict.py, which reads the
# evidence word; run it in the dir the run ran in): exit status from qc_tool's <log>.time (rc NA without one, which
# fails).
# Sign-off evidence (R117; round-17 finding: a session that printed no QB_PT_SIGNOFF line had signoff_fails 0 and passed):
# "signoff_lines N" = its QB_PT_SIGNOFF lines, and the evidence is bad without one, unless the session is no sign-off
# session (-nosignoff: the DMSA ECO, the ETM extraction, which print none).  Options -check / -nosignoff in any order.
qb_pt() {
    local log rc e p=0 x c k v sl F W= wd pl b we dn de chk=0 nos=0 ev=bad
    while :; do case ${1:-} in -check) chk=1; shift ;; -nosignoff) nos=1; shift ;; *) break ;; esac; done
    log=$1; pl=${1%.log}_parasitics.log; b=$(basename "$pl")
    if [ $chk = 1 ]; then
        rc=$(qb_time_rc "$log.time")
    else
        rm -f "$pl" "$b"
        QB_PT_PARA_LOG=$b qc_tool "$@"; rc=$?   # relative: DMSA scenario workers write theirs in their own work dirs
        if [ -f "$b" ] && ! [ "$b" -ef "$pl" ]; then mv "$b" "$pl"; fi
    fi
    e=$(grep -c '^Error' "$log"); [ -f "$pl" ] && p=$(grep -c '^Error' "$pl")
    wd=$(sed -n 's/^QB_PT_WORKDIR //p' "$log" | tail -n 1)
    if [ -n "$wd" ]; then
        W=$([ -d "$wd" ] && find "$wd" -mindepth 1 -maxdepth 2 -type f \( -name "$b" -o -name parasitics_command.log -o -name out.log \) -print) \
            || W=missing
        [ -n "$W" ] || W=nolog
    fi
    case $W in
    missing) W= we="NA (no work dir $wd)" ;;
    nolog) W= we="NA (no worker log in $wd)" ;;
    *) we=$(cat $W /dev/null | grep -c '^Error') ;;
    esac
    F="$W $([ -f "$pl" ] && echo "$pl")"
    dn=$(grep -c '^Thank you for using pt_shell!' "$log"); de=$(grep -c '^Diagnostics summary:.* error' "$log")
    x=$(cat "$log" $F /dev/null | grep -c 'XTALK-011')
    c=$(cat $F /dev/null | grep -h 'Reduced coupling capacitances' | awk '{s += $NF; n++} END {printf "%d (%d lines)", s, n}')
    k=$(cat $F /dev/null | grep -h 'Annotated coupling capacitances' | awk '{s += $NF; n++} END {printf "%d (%d reads)", s, n}')
    v=$(grep -h '^QB_PT_SIGNOFF' "$log" | qb_pt_signoff_fails "$(qb_pt_na_keys "$log")"); sl=$(grep -c '^QB_PT_SIGNOFF' "$log")
    [ "$rc" = 0 ] && [ "$e" = 0 ] && [ "$p" = 0 ] && [ "$we" = 0 ] && [ "$x" = 0 ] && [ "${c%% *}" = 0 ] && [ "${k%% *}" -gt 0 ] \
        && [ "$dn" = 1 ] && [ "$de" = 0 ] && { [ $nos = 1 ] || [ "${sl:-0}" -gt 0 ]; } && ev=ok
    echo "PT_ERRORS $(basename "$log") rc $rc errors ${e:-NA} parasitics_errors $p worker_errors $we xtalk011 $x reduced_coupling $c coupling_annotated $k completed $dn diagnostics_errors $de signoff_lines ${sl:-0}$([ $nos = 1 ] && echo ' (no sign-off session)') signoff_fails $v evidence $ev"
    [ $ev = ok ] && [ "$v" = 0 ]
}
# qb_pt_signoff_fails [<keys>]: QB_PT_SIGNOFF lines on stdin ("QB_PT_SIGNOFF <key> <count> ..."); prints how many counts
# fail: a count that is not an integer (R109; hunt round 12: "$i + 0" made a non-numeric count, e.g. NA or a missing
# value, 0 = pass) or not 0, but "n/a" of a key in <keys> (R119: the keys the session's QB_PT_NA lines give the reason
# for, signoff/pt/common.tcl qb_pt_na); and one per line that is not key / count pairs
# qb_pt_na_keys <log>: the keys a "QB_PT_NA <key> <reason>" line of <log> gives a not-applicable reason for, the reason
# being that the coverage has no check of the type: "report_analysis_coverage: no <key> check" or "...: <key> total 0 ..."
# (R121; round-20 finding: any reason line was accepted, also one of a type with untested checks).  signoff/verdict.py: the same
qb_pt_na_keys() { sed -En 's/^QB_PT_NA ([^ ]+) report_analysis_coverage: (no \1 check|\1 total 0 )(.*)?$/\1/p' "$1"; }
qb_pt_signoff_fails() {
    awk -v na=" ${1//[[:space:]]/ } " '{ if (NF < 3 || NF % 2 == 0) b++
        for (i = 3; i <= NF; i += 2) if (!($i == "n/a" && index(na, " " $(i - 1) " ")) && ($i !~ /^-?[0-9]+$/ || $i + 0 != 0)) b++ } END { print b + 0 }'
}
# qb_corners: site.tcl QC_SIGNOFF_CORNERS (every sign-off corner: PrimeTime sign-off / DMSA ECO, ICC2 MCMM, the block ETMs
# and the chip top, R71), read from the corner table itself.  Non-zero with a QB_FAIL line on stderr when tclsh or
# site.tcl fails or the list is empty (R92: that was an empty list with status 0, so the post / views loops ran over no
# corner and the step ended DONE).  A command substitution in a for list hides the status, so callers assign first:
#   cs=$(qb_corners) || exit 1; for c in $cs; do ...
qb_corners() {
    local c
    c=$(QC_KIT=${QC_KIT:--} tclsh <<< "if {[catch {source $ROOT/flow/tsmc65/site/site.tcl} e]} { puts stderr \$e; exit 1 }; puts \$::QC_SIGNOFF_CORNERS") \
        && [ -n "${c//[[:space:]]/}" ] && { echo "$c"; return 0; }
    echo "QB_FAIL qb_corners: no sign-off corner from $ROOT/flow/tsmc65/site/site.tcl (tclsh / site.tcl error or empty QC_SIGNOFF_CORNERS)" >&2
    return 1
}
# qb_kit_files: the kit files the flow reads by path (R115; round-16 hunt: only the site files were in a record), one
# "<role> <absolute path>" line each, sorted by role.  The one role table: a role is the provenance key of a kit file
# (common/deploy.sh VERSION kit_md5 lines, blocks/rgr/reference.txt, common/regress.sh check output); the path is resolved
# here, on the host, and recorded nowhere, so the repository carries no kit path or kit file name.  Roles:
#   tf               tech file (site.tcl QC_TF)           cell_lef    cell LEF (site/pnr.tcl QC_PNR_LEF)
#   cell_gds         cell GDS outputs.tcl merges (QC_PNR_GDS)   tlup_map    TLU+ layer map (QC_TLU_MAP)
#   tlup_<corner>    TLU+ file of each sign-off corner (QC_TLU / QC_TLU_FILE)
#   lib_db_<corner>  timing library .db of each sign-off corner (flow/tsmc65/common/lib.tcl qc_db)
#   liberty_<corner> its liberty text (QC_LIBDIR/QC_LIB(corner).lib: common/lib_cells.tcl, signoff/pt/common.tcl)
#   <mode>_deck      Calibre deck of each run mode drc ant fill odpo lvs, lvs_dfm the LVS deck's DFM include
#                    (signoff/calibre/cal.sh kit <key>)
#   cell_spice       cell spice of the LVS source (signoff/calibre/lvs_src.sh kit)
#   antenna_rule     Milkyway antenna rule file ICC2 reads (common/kit.tcl qb_antenna_rule_file, R117)
# Needs QC_KIT (qb_kit).  Non-zero with a QB_FAIL line on stderr when a lookup fails.
qb_kit_files() {
    local t k
    t=$(tclsh <<< "if {[catch {source $ROOT/flow/tsmc65/common/lib.tcl; source $ROOT/flow/tsmc65/site/pnr.tcl; source $QBF/common/kit.tcl
                                 puts \"antenna_rule [qb_antenna_rule_file]\"} e]} { puts stderr \$e; exit 1 }
        puts \"tf \$::QC_TF\"; puts \"cell_lef \$::QC_PNR_LEF\"; puts \"cell_gds \$::QC_PNR_GDS\"; puts \"tlup_map \$::QC_TLU_MAP\"
        foreach c \$::QC_SIGNOFF_CORNERS {
            puts \"tlup_\$c \$::QC_TLU/\$::QC_TLU_FILE(\$c)\"; puts \"lib_db_\$c [qc_db \$c]\"; puts \"liberty_\$c \$::QC_LIBDIR/\$::QC_LIB(\$c).lib\"
        }") || { echo "QB_FAIL qb_kit_files: site.tcl / site/pnr.tcl / common/kit.tcl" >&2; return 1; }
    for k in drc ant fill odpo lvs lvs_dfm; do
        t="$t"$'\n'"$([ $k = lvs_dfm ] && echo $k || echo ${k}_deck) $(bash "$QBF/signoff/calibre/cal.sh" kit $k)" \
            || { echo "QB_FAIL qb_kit_files: cal.sh kit $k" >&2; return 1; }
    done
    t="$t"$'\n'"cell_spice $(bash "$QBF/signoff/calibre/lvs_src.sh" kit)" || { echo "QB_FAIL qb_kit_files: lvs_src.sh kit" >&2; return 1; }
    LC_ALL=C sort -u <<< "$t"
}
# qb_snapshot_check: the flow snapshot this file belongs to (ROOT, common/deploy.sh) re-verified now, the one check of
# common/regress.sh check (manifest, site_now; R104, R115) and the verdict's snapshot_integrity gate (R130; before, only
# the regression re-checked a snapshot, so a column run signed off on a snapshot or kit file changed after its deploy):
#   "SNAPSHOT manifest PASS|FAIL files N md5_mismatch N unlisted_or_missing N"  md5sum -c of MANIFEST.md5 (every file but
#       itself, VERSION and the site files included) and no file it does not name; FAIL without a MANIFEST.md5
#   "SNAPSHOT site_now PASS|FAIL site_files N not_ok N kit_roles N not_ok <roles | none>"  md5sum -c of VERSION's site_md5
#       lines, and the kit roles resolved again from the snapshot (qb_kit && qb_kit_files), each file's md5 now = its
#       kit_md5 line; the roles that differ (or are missing on either side) are listed, never their paths
# Exit status 0 only if both PASS.
qb_snapshot_check() {
    local o r=0 b x m a k v
    if [ -s "$ROOT/MANIFEST.md5" ]; then
        o=$(cd "$ROOT" && md5sum --quiet -c MANIFEST.md5 2>&1); x=$?   # (files that differ or are gone: their ': FAILED'
        b=$(grep -c ': FAILED' <<< "$o"); [ $x = 0 ] || [ "$b" != 0 ] || b=NA   # lines; NA when md5sum fails without one, e.g. a bad line)
        x=$(cd "$ROOT" && LC_ALL=C comm -3 <(find . -type f ! -path ./MANIFEST.md5 -printf '%P\n' | LC_ALL=C sort) <(sed 's/^[0-9a-f]*  //' MANIFEST.md5 | LC_ALL=C sort) | grep -c .)
        m="files $(wc -l < "$ROOT/MANIFEST.md5") md5_mismatch $b unlisted_or_missing $x"
    else m="no MANIFEST.md5 in $ROOT"; fi
    [[ $m == "files "[1-9]*" md5_mismatch 0 unlisted_or_missing 0" ]] && echo "SNAPSHOT manifest PASS $m" || { echo "SNAPSHOT manifest FAIL $m"; r=1; }
    v=$(cat "$ROOT/VERSION" 2> /dev/null)
    a=$(sed -n 's/^site_md5 \([0-9a-f]*\) \(.*\)$/\1  \2/p' <<< "$v" | (cd "$ROOT" && md5sum -c 2>&1) | grep -vc ': OK$')
    k=$( (set +u; qb_kit && qb_kit_files) 2> /dev/null) || k=
    b=$(while read -r x o; do [ -n "$x" ] || continue; echo "kit_md5 $x $({ [ -f "$o" ] && md5sum < "$o" || echo unreadable; } | cut -c1-32)"; done <<< "$k" \
        | LC_ALL=C sort | LC_ALL=C comm -3 - <(grep '^kit_md5 ' <<< "$v" | LC_ALL=C sort) | awk '{ print $2 }' | LC_ALL=C sort -u | tr '\n' ' ')
    m="site_files $(grep -c '^site_md5 ' <<< "$v") not_ok $a kit_roles $(grep -c '^kit_md5 ' <<< "$v") not_ok ${b:-none}"
    [[ $m =~ ^site_files\ [1-9][0-9]*\ not_ok\ 0\ kit_roles\ [1-9][0-9]*\ not_ok\ none\ ?$ ]] && echo "SNAPSHOT site_now PASS $m" \
        || { echo "SNAPSHOT site_now FAIL $m"; r=1; }
    return $r
}
# qb_time_rc <file>: the exit status a GNU "/usr/bin/time -v" record <file> holds (qc_tool's <log>.time, signoff/calibre/
# cal.sh cal_<mode>.time): its one "Exit status" value; "signal<N>" when it has "Command terminated by signal <N>" (R118;
# round-18 finding, [M] tau14 / tau04: a process killed by a signal has "Exit status: 0" in the record, time itself exits
# 128 + N); NA without exactly one value (no record).  qb_pt / qb_icc2 -check, signoff/verdict.py cal_exit
qb_time_rc() {
    [ -f "$1" ] || { echo NA; return; }
    awk '/^Command terminated by signal [0-9]+$/ { s = "signal" $NF } /^[[:space:]]*Exit status: / { n++; x = $NF }
        END { print s != "" ? s : n == 1 ? x : "NA" }' "$1"
}
# qb_wait: wait for every background job of this shell; non-zero if any of them failed
qb_wait() { local j r=0; for j in $(jobs -p); do wait "$j" || r=1; done; return $r; }
# qb_icc2 <rundir> <step> [icc2_shell|icc2_lm_shell]: ICC2 step flow/icc2/<step>.tcl (Q-2019.12-SP2) in <rundir>, log
# <rundir>/<step>.log (+ .time); env QB_ICC2_CFG = block config.  One ICC2_STEP line; non-zero unless the tool exited 0,
# the log has the step's QB_ICC2_DONE marker and no '^Error' line, and the tool's own Error-message count is 0.
# The marker is the whole line "QB_ICC2_DONE <step>" or "QB_ICC2_DONE <step> label <label>" (R121; round-20 finding: a
# prefix match, so step eco took the marker "QB_ICC2_DONE eco2"; the ECO step's marker is "QB_ICC2_DONE eco label <label>",
# icc2/eco.tcl).
# That count (R92): the errors of a command run under redirect go to the variable / report file, not the log ([M]
# size_cell on a missing cell under redirect: 0 '^Error' log lines, get_message_info -error_count 2), so the step runs
# through <rundir>/<step>.run.tcl = the step script, then one QB_ICC2_MSG line with get_message_info -error_count.
# qb_icc2 -check <rundir> <step>: the same gate on the log of a finished step, no tool run (signoff/verdict.py icc2_log:
# every ICC2 step of out/'s label chain, R111; R106: its abstract_log gate read only the done marker and the '^Error'
# lines; common/block.sh: the route step before a pnr range from outputs): the exit status from qc_tool's <log>.time
# (rc NA without one, which fails).
# The completion record (R113; hunt round 14 on f9f2580: nothing recorded the order the steps finished in, so a partial
# re-run place .. cts followed by a pnr range from outputs signed off the route label of the layout before): a step that
# passes appends "icc2_done <step> <label> <epoch>" to <rundir>/summary.txt, <label> from the log's last QB_ICC2_DONE
# marker ("QB_ICC2_DONE <label>" or "QB_ICC2_DONE <step> label <label>").  summary.txt is append-only, so the line order
# is the order of completion, read from the content alone (a copied run dir keeps it, its mtimes need not):
# common/block.sh blk_done_order (the pnr range from outputs; signoff/verdict.py step_order).
ICC2_BIN=${QB_ICC2_BIN:-/CMC/tools/synopsys/icc2_vQ-2019.12-SP2/icc2/Q-2019.12-SP2/bin}
qb_icc2() {
    local d s sh log rc e m n chk=0
    if [ "$1" = -check ]; then chk=1; shift; fi
    d=$1 s=$2 sh=${3:-icc2_shell}; log=$d/$s.log
    . "$ROOT/flow/tsmc65/common/tool.sh"
    if [ $chk = 1 ]; then
        rc=$(qb_time_rc "$log.time")
    else
        mkdir -p "$d"; cd "$d" || return 1
        printf 'source %s\nputs "QB_ICC2_MSG %s errors [get_message_info -error_count]"\n' "$QBF/icc2/$s.tcl" "$s" > "$d/$s.run.tcl"
        QB_ICC2_RUN=$d qc_tool "$log" "setenv LD_PRELOAD /lib64/libz.so.1; $ICC2_BIN/$sh -batch -f $d/$s.run.tcl"; rc=$?
    fi
    e=$(grep -c '^Error' "$log" 2> /dev/null); m=$(sed -n "s/^QB_ICC2_MSG $s errors //p" "$log" 2> /dev/null | tail -n 1)
    n=$(awk -v s="$s" '$1 == "QB_ICC2_DONE" && $2 == s && (NF == 2 || (NF == 4 && $3 == "label")) { n++ } END { print n + 0 }' "$log" 2> /dev/null)
    echo "ICC2_STEP $s rc $rc errors ${e:-NA} tool_errors ${m:-NA} done ${n:-0} $(qc_time "$log")"
    [ "$rc" = 0 ] && [ "$e" = 0 ] && [ "$m" = 0 ] && [ "${n:-0}" -gt 0 ] || return 1
    [ $chk = 1 ] || awk -v s="$s" -v t="$(date +%s)" '$1 == "QB_ICC2_DONE" { l = ($3 == "label" ? $4 : $2) }
        END { if (l == "") exit 1; print "icc2_done", s, l, t }' "$log" >> "$d/summary.txt"
}
