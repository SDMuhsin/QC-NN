#!/usr/bin/env bash
# Self-test of the chip bench tb_qf_chip and of its RTL-sim script run_tb_qf_chip.sh, with the stand-in chip
# qf_chip_standin.sv in place of the chip RTL: the bench is a gate, so it must PASS on correct behaviour, FAIL on every
# seeded fault (for the right reason: the first MISMATCH line names the faulty item) and refuse bad vectors.
#   fp16acc/hw/tb/test_tb_qf_chip.sh VECROOT
# VECROOT: vectors of `python3 -m fp16acc.compile.export`: prog/ and three or more img*/ directories (the first three
# are run, back to back).  Two builds: RTL mode through run_tb_qf_chip.sh (its run.sh contract: the QB_FPGA_*
# environment, the stand-in as QB_FPGA_SRCS) and port-only mode (+define+QBT_GLS, the stand-in in place of the routed
# netlist; Verilator here, VCS in run.sh sim).  The PASS lines are tested with the regular expressions of run.sh.
# Core-write faults must FAIL in RTL mode and PASS in port-only mode (no internal probe there).
# Prints one line per case "ok|BAD <case>  <evidence>", then "failed cases: <n>"; exit status non-zero if any is BAD.
# Work dir: QF_TB_WORK (kept), else a fresh mktemp directory under fp16acc/hw/tb, removed on exit.
set -u
. "$(cd "$(dirname "$0")" && pwd)/qf_bench.sh"
[ $# = 1 ] && [ -d "$1/prog" ] || { echo "usage: test_tb_qf_chip.sh VECROOT (with prog/ and img*/)"; exit 1; }
V=$(realpath -e "$1") P=$V/prog
mapfile -t I < <(ls -d "$V"/img*/ | head -n 3 | sed 's#/$##')
[ ${#I[@]} = 3 ] || { echo "test_tb_qf_chip.sh: need three img*/ directories in $V"; exit 1; }
qf_work
W=$QF_D TB=$QF_HERE/tb_qf_chip.sv SI=$QF_HERE/qf_chip_standin.sv
QS=("+qs_prog=$P" +qs_n=3 "+qs_img0=${I[0]}" "+qs_img1=${I[1]}" "+qs_img2=${I[2]}")
RTL_RE='^QF_CHIP_TB images 3 done 3 .* distinct 3 PASS$'                       # run.sh rtlsim
GLS_RE='^QF_CHIP_TB GLS images ([0-9]+) done \1 .* distinct \1 .*PASS$'          # run.sh sim, verdict (field 4 = N)
FAIL_RE='^QF_CHIP_TB (GLS )?images [0-9]+ done [0-9]+ .* FAIL$'
bad=0

verdict() {    # <case> <ok 0|1> <evidence>
    if [ "$2" = 1 ]; then echo "ok $1  $3"; else echo "BAD $1  $3"; bad=$((bad + 1)); fi
}

# judge <case> <rtl|gls> <pass|fail|refuse> <exit status> [<key>]: the log <W>/<case>.log against the expectation
# (pass: the PASS line contains <key>);
# fail: the first MISMATCH line contains <key> (later ones may be consequences: e.g. the stand-in misbehaving after
# writes the bench sent while it was not ready); refuse: the REFUSED line contains <key>
judge() {
    local c=$1 m=$2 e=$3 rc=$4 k=${5:-} l=$W/$1.log re=$RTL_RE ok=0 ev
    [ "$m" = gls ] && re=$GLS_RE
    case $e in
    pass)
        ev=$(grep -E -m 1 '^QF_CHIP_TB' "$l" | cut -c1-200)
        if [ "$rc" = 0 ] && grep -Eq "$re" "$l" && ! grep -q '^QS_STANDIN' "$l" && [[ $ev == *"$k"* ]]; then ok=1; fi
        if [ "$m" = gls ] && [ "$(grep -E "$re" "$l" | awk '{ print $4 }')" != 3 ]; then ok=0; fi ;;
    fail)
        ev="$(grep -E -m 1 "$FAIL_RE" "$l" | cut -c1-150) | $(grep -m 1 '^MISMATCH' "$l" | cut -c1-150)"
        if [ "$rc" != 0 ] && grep -Eq "$FAIL_RE" "$l" && ! grep -Eq "$RTL_RE|$GLS_RE" "$l" &&
           grep -m 1 '^MISMATCH' "$l" | grep -qF -- "$k"; then ok=1; fi ;;
    refuse)
        ev=$(grep -m 1 'QF_CHIP_TB REFUSED' "$l" | cut -c1-200)
        if [ "$rc" != 0 ] && grep -qF -- "$k" <<< "$ev" && ! grep -Eq '^QF_CHIP_TB (GLS )?images' "$l"; then ok=1; fi ;;
    esac
    verdict "$c" $ok "$ev"
}

# sim <rtl|gls> <case> <prog dir> <img dir>... -- <plusarg>...: the compiled bench + stand-in, log <W>/<case>.log
sim() {
    local m=$1 c=$2 p=$3 a=() i=0; shift 3
    while [ "$1" != -- ]; do a+=("+dir$i=$1"); i=$((i + 1)); shift; done
    shift
    mkdir -p "$W/$c"
    "$W/$m/obj/sim" "+prog=$p" "+n=$i" "${a[@]}" "+out=$W/$c" +tag=_t "${QS[@]}" "$@" > "$W/$c.log" 2>&1
}

# script <case> <out dir> <env assignment>...: run_tb_qf_chip.sh on the three images as run.sh rtlsim calls it
script() {
    local c=$1 o=$2; shift 2
    mkdir -p "$o"
    env QB_FPGA_SRCS="$SI" QB_FPGA_DEFS= QB_FPGA_TB="$TB" QB_FPGA_TB_TOP=tb_qf_chip QB_FPGA_OUT="$o" QB_FPGA_TAG=_fpga_rtl \
        QF_CHIP_PLUS="${QS[*]}" "$@" "$QF_HERE/run_tb_qf_chip.sh" "$P" "${I[@]}" > "$W/$c.log" 2>&1
}

# ---- good case, RTL mode through the script (also builds the RTL-mode bench used below); logits files = logits.txt
script good_rtl "$W/rtl"; rc=$?
judge good_rtl rtl pass $rc
s=1
for i in 0 1 2; do cmp -s "$W/rtl/logits_img${i}_fpga_rtl.txt" "${I[$i]}/logits.txt" || s=0; done
verdict logits_files_rtl $s "rtl/logits_img<i>_fpga_rtl.txt = logits.txt (3 images)"
# ---- heartbeat of the good run (judged above with the heartbeat lines in the log): >= 17 lines, cycles strictly
# increasing multiples of 16384, no line that the echo greps of run.sh (QF_CHIP|MISMATCH|ERROR|Error|Fatal) would pick up
n=$(grep -c '^TB_HEARTBEAT cycle ' "$W/good_rtl.log")
s=0
if [ "$n" -ge 17 ] && [ "$(grep -c -E 'QF_CHIP|MISMATCH|ERROR|Error|Fatal' <(grep '^TB_HEARTBEAT' "$W/good_rtl.log"))" = 0 ]; then
    grep '^TB_HEARTBEAT cycle ' "$W/good_rtl.log" | awk 'BEGIN { s = 1 } $3 % 16384 != 0 || $3 <= p { s = 0 } { p = $3 } END { exit !s }' && s=1
fi
verdict heartbeat_rtl $s "$n TB_HEARTBEAT lines, last: $(grep '^TB_HEARTBEAT' "$W/good_rtl.log" | tail -n 1 | cut -c1-100)"
# ---- port-only build (the stand-in as the netlist)
mkdir -p "$W/gls"
"$QF_VL" --binary -j 8 -Wno-fatal -Werror-USERFATAL +define+QBT_GLS --Mdir "$W/gls/obj" -o sim --top-module tb_qf_chip \
    "$SI" "$TB" > "$W/gls/build.log" 2>&1 || tail -n 20 "$W/gls/build.log"
sim gls good_gls "$P" "${I[@]}" --; judge good_gls gls pass $?
for m in rtl gls; do
    sim $m edge_$m "$P" "${I[@]}" -- +qs_fault=edge; judge edge_$m $m pass $?
done
# ---- seeded faults: <fault>:<key of the first MISMATCH line>; wr_* only visible in RTL mode
F=("logit_val:logit class 37" "logit_miss:before the 100th logit" "logit_extra:beyond the 100th logit"
   "logit_swap:logit 10: lo_idx 11" "lo_stray:lo_vld (lo_idx 0) outside an image" "err_pulse:err 1"
   "idle_never:not back to 1" "idle_nofall:did not fall within" "fall9:did not fall within" "rise65:not back to 1"
   "late:timeout" "rst_idle:last cycle of reset" "noprog:lo_val 0"
   "wr_data:core write 40001 (writes.txt line 40001)" "wr_addr:core write 40001 (writes.txt line 40001)"
   "wr_miss:core write 40001 (writes.txt line 40001)" "wr_extra:core write 40002 (writes.txt line 40002)"
   "wr_stray:core write (cw_vld) outside an image")
for x in "${F[@]}"; do
    f=${x%%:*} k=${x#*:}
    for m in rtl gls; do
        sim $m ${f}_$m "$P" "${I[@]}" -- "+qs_fault=$f"; rc=$?
        if [ $m = gls ] && [[ $f == wr_* ]]; then judge "${f}_$m" $m pass $rc; else judge "${f}_$m" $m fail $rc "$k"; fi
    done
done
for m in rtl gls; do   # a stray logit after the last image (the bench's tail)
    sim $m lo_stray_last_$m "$P" "${I[@]}" -- +qs_fault=lo_stray +qs_fimg=2; judge lo_stray_last_$m $m fail $? "outside an image"
done
# ---- reset in the middle of image 0, then all images again without a program reload
script abort_rtl "$W/rtl" QF_CHIP_PLUS="${QS[*]} +abort=5000"; judge abort_rtl rtl pass $? " abort 5000 "
sim gls abort_gls "$P" "${I[@]}" -- +abort=60000; judge abort_gls gls pass $? " abort 60000 "
# ---- +hammer: junk write + h_go in every cycle in which the port showed st_idle 0 inside a busy period; the chip must
# ignore them (same PASS, same logits; every busy period hit up to its last 0 cycle: "..0" on the QF_CHIP hammer line).
# busy_accept (the stand-in takes the inputs of that last cycle) must FAIL with +hammer and PASS without it.
for m in rtl gls; do
    sim $m hammer_$m "$P" "${I[@]}" -- +hammer; judge hammer_$m $m pass $? " hammer "
    s=1
    for i in 0 1 2; do cmp -s "$W/hammer_$m/logits_img${i}_t.txt" "${I[$i]}/logits.txt" || s=0; done
    h=$(grep -m 1 '^QF_CHIP hammer' "$W/hammer_$m.log")
    if [ -z "$h" ] || grep -q ' none' <<< "$h" || grep -oE '\.\.[^ ]+' <<< "$h" | grep -qvx '\.\.0'; then s=0; fi
    verdict hammer_logits_hits_$m $s "logits = logits.txt; ${h:0:150}"
    sim $m hammer_abort_$m "$P" "${I[@]}" -- +hammer +abort=5000; judge hammer_abort_$m $m pass $? " abort 5000 hammer "
    sim $m busy_accept_hammer_$m "$P" "${I[@]}" -- +hammer +qs_fault=busy_accept
    judge busy_accept_hammer_$m $m fail $? "st_idle 0 while idle (before h_go)"
    sim $m busy_accept_$m "$P" "${I[@]}" -- +qs_fault=busy_accept; judge busy_accept_$m $m pass $?
done
# ---- random initial values of everything without a reset (script option)
script randinit_rtl "$W/rand" QF_CHIP_RANDINIT=7; judge randinit_rtl rtl pass $?
# ---- refused vectors
T=$W/vt
mkdir -p "$T/prog_short" "$T/img_short" "$T/lg_short" "$T/wr_short" "$T/img_bad" "$T/img_sel" "$T/same_lg"
head -n -1 "$P/prog.txt" > "$T/prog_short/prog.txt"; cp "$P/timeout.txt" "$T/prog_short/"
for d in img_short lg_short wr_short img_bad img_sel; do cp "${I[1]}/img.txt" "${I[1]}/logits.txt" "${I[1]}/writes.txt" "$T/$d/"; done
head -n -1 "${I[1]}/img.txt" > "$T/img_short/img.txt"
head -n -1 "${I[1]}/logits.txt" > "$T/lg_short/logits.txt"
head -n -1 "${I[1]}/writes.txt" > "$T/wr_short/writes.txt"
sed '5s/.$//' "${I[1]}/img.txt" > "$T/img_bad/img.txt"
sed '5s/^5 /4 /' "${I[1]}/img.txt" > "$T/img_sel/img.txt"
cp "${I[2]}/img.txt" "${I[2]}/writes.txt" "$T/same_lg/"; cp "${I[0]}/logits.txt" "$T/same_lg/"
sim rtl same_img "$P" "${I[0]}" "${I[0]}" --; judge same_img rtl refuse $? "have equal img.txt"
sim gls same_img_gls "$P" "${I[0]}" "${I[1]}" "${I[0]}" --; judge same_img_gls gls refuse $? "have equal img.txt"
sim rtl same_lg "$P" "${I[0]}" "$T/same_lg" --; judge same_lg rtl refuse $? "have equal logits.txt"
sim rtl prog_short "$T/prog_short" "${I[@]}" --; judge prog_short rtl refuse $? "30687 lines, need 30688"
sim rtl img_short "$P" "${I[0]}" "$T/img_short" --; judge img_short rtl refuse $? "1023 lines, need 1024"
sim rtl lg_short "$P" "${I[0]}" "$T/lg_short" --; judge lg_short rtl refuse $? "99 lines, need 100"
sim rtl wr_short "$P" "${I[0]}" "$T/wr_short" --; judge wr_short rtl refuse $? "76799 lines, need 76800"
sim rtl img_bad "$P" "${I[0]}" "$T/img_bad" --; judge img_bad rtl refuse $? "img.txt line 5 malformed"
sim rtl img_sel "$P" "${I[0]}" "$T/img_sel" --; judge img_sel rtl refuse $? "line 5: sel 4 outside 5..5"
sim gls lg_short_gls "$P" "${I[0]}" "$T/lg_short" --; judge lg_short_gls gls refuse $? "99 lines, need 100"
echo "failed cases: $bad"
[ $bad = 0 ]
