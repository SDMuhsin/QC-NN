#!/usr/bin/env bash
# Verilator bench of the window former win feeding real leaf PEs (tb_lpe for binary layers, tb_lpe_i8 for int8 layers, WIN = 1) on the vectors of
# export_win.py (geometry and PE count from DIR/geo.txt): every patch delivered to every PE is compared with the golden patch, every PE output with
# the golden raw sum / compare bit.   exit status 0 = PASS
#   qc18bacc/hw/rd/tb/run_win.sh <vector dir> [mutant]
# mutant (seeded RTL fault in a scratch copy of the RTL; the bench must FAIL): pad (top padding row not cleared), row (window rows one row off),
#   phase (window columns read one column late: wrong stride phase, odd instead of even columns at stride 2).
# Environment: QB_TB_WORK (build dir root, default /tmp/$USER/qc18bacc/rd), VERILATOR, LPE_PLUSARGS (e.g. "+inpix=3" = input producer at 3 cycles per
# pixel, "+gap=N" idle cycles between two PE starts).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); RTL=$HERE/../rtl
VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}
DIR=$1; MUT=${2:-}
read -r WK WS WW WH WNB WINB NPE < "$DIR/geo.txt"
WORK=${QB_TB_WORK:-/tmp/${USER:-$(id -un)}/qc18bacc/rd}/win_${WK}_${WS}_${WW}_${WNB}_${WINB}_$NPE${MUT:+_$MUT}
SRC=$RTL
mkdir -p "$WORK"
if [ -n "$MUT" ]; then
    SRC=$WORK/rtl
    mkdir -p "$SRC"
    cp "$RTL"/*.sv "$SRC"/
    case "$MUT" in
        pad)   sed -i 's/colz || oy == 0}/colz}/' "$SRC/win_fmt.sv" ;;
        row)   sed -i 's/2.(int.(oy) \* S - 1)/2'"'"'(int'"'"'(oy) * S)/' "$SRC/win_fmt.sv" ;;
        phase) sed -i 's/XB.(rj - 1)/XB'"'"'(rj)/' "$SRC/win_fmt.sv" ;;
        *) echo "unknown mutant $MUT"; exit 2 ;;
    esac
    if diff -rq "$RTL" "$SRC" > /dev/null; then echo "mutant $MUT did not change the RTL"; exit 2; fi
fi
. "$HERE/win_src.sh"
WINSRC=$(win_src "$SRC" "$HERE")
if [ "$WINB" = 1 ]; then
    TOP=tb_lpe; MARK=LPE_TB
    PESRC="$SRC/lpe_seq.sv $SRC/lpe_mem.sv $SRC/lpe_sel.sv $SRC/lpe_acc.sv $SRC/lpe.sv $SRC/lpe_chain.sv"
else
    TOP=tb_lpe_i8; MARK=LPE_I8_TB
    PESRC="$SRC/lpe_i8_seq.sv $SRC/lpe_mem.sv $SRC/lpe_sel.sv $SRC/lpe_i8_dsp.sv $SRC/lpe_i8_acc.sv $SRC/lpe_i8.sv $SRC/lpe_i8_chain.sv $HERE/dsp48e2_model.sv"
fi
if [ ! -x "$WORK/obj/sim" ] || [ -n "$(find "$SRC" "$HERE/$TOP.sv" "$HERE/tb_win_drv.sv" -newer "$WORK/obj/sim" -print -quit)" ]; then
    "$VL" --binary --timing -j 8 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNOPTFLAT --Mdir "$WORK/obj" -o sim -GNPE="$NPE" -GWIN=1 \
        -GWK="$WK" -GWS="$WS" -GWW="$WW" -GWH="$WH" -GWNB="$WNB" --top-module "$TOP" $PESRC $WINSRC "$HERE/$TOP.sv" > "$WORK/build.log" 2>&1 \
        || { tail -40 "$WORK/build.log"; exit 1; }
fi
LOG=$WORK/sim_$(basename "$DIR").log
"$WORK/obj/sim" +dir="$DIR" ${LPE_PLUSARGS:-} > "$LOG" 2>&1 || true
grep -E "$MARK|WIN_TB|CYC|COUNT|MISMATCH|EXTRA|OVERWRITE|Error|error|Fatal" "$LOG" | head -40
grep -q "$MARK .* PASS" "$LOG" && ! grep -qE 'Error|Fatal' "$LOG"
