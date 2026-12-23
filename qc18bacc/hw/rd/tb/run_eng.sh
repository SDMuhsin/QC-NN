#!/usr/bin/env bash
# Whole-layer Verilator bench of the layer engine eng_i8 (tb_eng.sv) on the vectors of export_eng.py:
#   qc18bacc/hw/rd/tb/run_eng.sh <vector dir> <b6.c1|b6.sc|b6.c2> <npe> [mutant]      exit status 0 = PASS
# mutant (seeded RTL fault in a scratch copy of the RTL; the bench must FAIL): merge_drop (the PE chain does not add the next PE's lead-in sum),
#   res (the lane drops the residual add, b6.c2 only).  A wrong lane parameter row is seeded in the vectors: export_eng.py --fault lane_row.
# ENG_DH = group-buffer entries per PE of eng_col (default 2; 4 for b6.sc: one chunk per group, a group every few cycles, the slot round trip is ~16 cycles),
# ENG_NBK = pixel RAM banks (default 3).
# Plusargs (ENG_PLUSARGS): +bp=PERCENT output back-pressure.  Environment: QB_TB_WORK (build dir root, default /tmp/$USER/qc18bacc/rd), VERILATOR, ENG_DEFS.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); RTL=$HERE/../rtl
. "$HERE/win_src.sh"
VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}
DIR=$1; LAYER=$2; NPE=$3; MUT=${4:-}
NBK=${ENG_NBK:-3}
case "$LAYER" in
    b6.c1) G="-GKIND=0 -GK=3 -GS=2 -GW=8 -GH=8 -GNB=8 -GNL=3"; DHL=2 ;;
    b6.sc) G="-GKIND=1 -GK=1 -GS=2 -GW=8 -GH=8 -GNB=8 -GNL=3"; DHL=4 ;;
    b6.c2) G="-GKIND=2 -GK=3 -GS=1 -GW=4 -GH=4 -GNB=16 -GNL=3"; DHL=2 ;;
    *) echo "unknown layer $LAYER"; exit 2 ;;
esac
DH=${ENG_DH:-$DHL}
BUILD=$(printf %s "$G ${ENG_DEFS:-}" | md5sum | cut -c1-6)      # the layer parameters are part of the build directory name
WORK=${QB_TB_WORK:-/tmp/${USER:-$(id -un)}/qc18bacc/rd}/eng_${LAYER}_npe${NPE}_dh${DH}_nb${NBK}_$BUILD${MUT:+_$MUT}
SRC=$RTL
mkdir -p "$WORK"
DEFS=${ENG_DEFS:-}
if [ -n "$MUT" ]; then
    SRC=$WORK/rtl
    mkdir -p "$SRC"
    cp "$RTL"/*.sv "$SRC"/
    case "$MUT" in
        merge_drop) sed -i 's/48.(\$signed(carry_in\[ACC_W\*i +: ACC_W\]))/48'"'"'d0/' "$SRC/lpe_i8_acc.sv" ;;
        res)        DEFS="$DEFS -DRQW_MUT_RES" ;;
        *) echo "unknown mutant $MUT"; exit 2 ;;
    esac
    if [ "$MUT" != res ] && diff -rq "$RTL" "$SRC" > /dev/null; then echo "mutant $MUT did not change the RTL"; exit 2; fi
fi
PE="$SRC/lpe_i8_seq.sv $SRC/lpe_mem.sv $SRC/lpe_sel.sv $SRC/lpe_i8_dsp.sv $SRC/lpe_i8_acc.sv $SRC/lpe_i8.sv $SRC/lpe_i8_chain.sv $HERE/dsp48e2_model.sv"
RQ="$SRC/rqw_pkg.sv $SRC/rqw_mac.sv $SRC/rqw_rnd.sv $SRC/rqw_fin.sv $SRC/rqw_lane.sv"
ENG="$SRC/eng_bcast.sv $SRC/eng_pg.sv $SRC/eng_col.sv $SRC/eng_res.sv $SRC/eng_fifo.sv $SRC/eng_lane.sv $SRC/eng_out.sv $SRC/eng_i8.sv"
WIN=$(win_src "$SRC" "$HERE" | sed "s# $HERE/tb_win_drv.sv##")
if [ ! -x "$WORK/obj/sim" ] || [ -n "$(find "$SRC" "$HERE/tb_eng.sv" "$HERE/dsp48e2_model.sv" -newer "$WORK/obj/sim" -print -quit)" ]; then
    "$VL" --binary --timing -j 8 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNOPTFLAT -Wno-MULTIDRIVEN --Mdir "$WORK/obj" -o sim $G -GNPE="$NPE" -GDH="$DH" -GNBK="$NBK" $DEFS \
        --top-module tb_eng $PE $RQ $WIN $ENG "$HERE/tb_eng.sv" > "$WORK/build.log" 2>&1 || { tail -40 "$WORK/build.log"; exit 1; }
fi
LOG=$WORK/sim_$(basename "$DIR").log
"$WORK/obj/sim" +dir="$DIR" ${ENG_PLUSARGS:-} > "$LOG" 2>&1 || true
grep -E 'ENG_TB|IMG|CYC|STALL|MISMATCH|Error|error|Fatal|%Warning-ASSERT|watchdog' "$LOG" | head -40
echo "ENG_LOG $LOG"
grep -q 'ENG_TB PASS' "$LOG" && ! grep -qE 'Error|Fatal' "$LOG"
