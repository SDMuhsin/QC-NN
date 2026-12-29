#!/usr/bin/env bash
# Whole-layer Verilator bench of the binary layer engine eng_bin (tb_bin.sv) or the head stage eng_hm (tb_hm.sv, b6.hm) on the vectors of export_bin.py (the engine generics come from DIR/gen.txt):
#   qc18bacc/hw/rd/tb/run_bin.sh <vector dir> [mutant]      exit status 0 = PASS
# mutant (seeded RTL fault in a scratch copy of the RTL; the bench must FAIL): merge_drop (the PE chain does not add the next PE's lead-in sum), res (the lane drops the
# residual of a conv-shortcut block: a layer with RMODE 1, b2.c2 / b4.c2), phase (window columns read one column late: wrong stride phase, a stride-2 layer),
# thr_inv (the threshold lane ignores the gain direction of its rows: a c1 pass with a negative-gain channel), bits_addr (the map assembler eng_bits reads its byte RAMs at the wrong read address: lowest address bit inverted).
# A wrong lane parameter row / threshold is seeded in the vectors: export_bin.py --fault lane_row (bsc / bc2) / thr_off (bc1).
# Plusargs (BIN_PLUSARGS): +bp=PERCENT output back-pressure, +trace.  Environment: QB_TB_WORK (build dir root, required), VERILATOR.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); RTL=$HERE/../rtl
. "$HERE/win_src.sh"
. "$HERE/eng_src.sh"
VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}
DIR=$1; MUT=${2:-}
G=$(cat "$DIR/gen.txt"); TOP=$(cat "$DIR/top.txt")
BUILD=$(printf %s "$G" | md5sum | cut -c1-6)                    # the layer parameters are part of the build directory name
WORK=${QB_TB_WORK:?set QB_TB_WORK to a scratch directory}/bin_$BUILD${MUT:+_$MUT}
SRC=$RTL
mkdir -p "$WORK"
DEFS=
if [ -n "$MUT" ]; then
    SRC=$WORK/rtl
    mkdir -p "$SRC"
    cp "$RTL"/*.sv "$SRC"/
    case "$MUT" in
        merge_drop) sed -i "s/(f_mrg ? carry_in\[ACC_W\*i +: ACC_W\] : '0)/'0/" "$SRC/lpe_acc.sv" ;;
        res)        DEFS="-DRQ_MUT_RES" ;;
        thr_inv)    DEFS="-DTL_MUT_INV" ;;
        bits_addr)  sed -i 's/assign ra = a1;/assign ra = {a1[XB+WJ-1:1], ~a1[0]};/' "$SRC/eng_bits.sv" ;;
        phase)      sed -i 's/XB.(rj - 1)/XB'"'"'(rj)/' "$SRC/win_fmt.sv" ;;
        *) echo "unknown mutant $MUT"; exit 2 ;;
    esac
    if [ "$MUT" != res ] && [ "$MUT" != thr_inv ] && diff -rq "$RTL" "$SRC" > /dev/null; then echo "mutant $MUT did not change the RTL"; exit 2; fi
fi
PE="$SRC/lpe_seq.sv $SRC/lpe_mem.sv $SRC/lpe_sel.sv $SRC/lpe_acc.sv $SRC/lpe.sv $SRC/lpe_chain.sv"
WIN=$(win_src "$SRC" "$HERE" | sed "s# $HERE/tb_win_drv.sv##")
ENG="$(eng_src "$SRC") $SRC/eng_bl.sv $SRC/eng_tl.sv $SRC/eng_bits.sv $SRC/eng_bin.sv $SRC/eng_hm.sv"
if [ ! -x "$WORK/obj/sim" ] || [ -n "$(find "$SRC" "$HERE/$TOP.sv" -newer "$WORK/obj/sim" -print -quit)" ]; then
    "$VL" --binary --timing -j 8 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNOPTFLAT -Wno-MULTIDRIVEN --Mdir "$WORK/obj" -o sim $G $DEFS \
        --top-module $TOP $PE $(lane_src "$SRC") $WIN $ENG "$HERE/$TOP.sv" > "$WORK/build.log" 2>&1 || { tail -40 "$WORK/build.log"; exit 1; }
fi
LOG=$WORK/sim_$(basename "$DIR").log
"$WORK/obj/sim" +dir="$DIR" ${BIN_PLUSARGS:-} > "$LOG" 2>&1 || true
grep -E 'BIN_TB|IMG|CYC|STALL|MISMATCH|Error|error|Fatal|%Warning-ASSERT|watchdog' "$LOG" | head -40
echo "BIN_LOG $LOG"
grep -q 'BIN_TB PASS' "$LOG" && ! grep -qE 'Error|Fatal' "$LOG"
