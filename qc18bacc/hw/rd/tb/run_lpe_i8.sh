#!/usr/bin/env bash
# Verilator bench of lpe_i8_chain (tb_lpe_i8.sv) on the vectors of export_lpe_i8.py:
#   qc18bacc/hw/rd/tb/run_lpe_i8.sh <vector dir> <npe> [mutant]   builds the simulator for NPE = <npe> (once) and runs it; exit status 0 = PASS
# mutant (seeded RTL fault, applied to a scratch copy of the RTL; the bench must FAIL): shift (wrong plane shift), sign (sign plane dropped),
#   sign_pos (sign plane added with the wrong sign), merge_drop (carry of the next PE not added), merge_all (carry added at every segment start),
#   nowait (the lead-out segment does not wait for the next PE's lead-in sum), ackread (the old handshake: the lead-in valid is cleared when the
#   consumer READS the sum, not when it issues its lead-out item).
#   run_lpe_i8.sh --directed <best.pt> <scratch dir>   directed tests: carry-wait (b6.c2, 63 PEs, chunk 0 empty, others dense: nominal PASS,
#   nowait FAIL) and carry race (b6.c1, 61 PEs, worst-case distinct pixels, one row per PE and short pixels: nominal PASS, ackread FAIL).
# Plusargs (LPE_PLUSARGS): +gap=N idle cycles between two starts.  Environment: QB_TB_WORK (build dir root, default /tmp/$USER/qc18bacc/rd), VERILATOR.
set -eu
if [ "${1:-}" = "--directed" ]; then
    HERE=$(cd "$(dirname "$0")" && pwd)
    D=$3/c2-skew63
    CUDA_VISIBLE_DEVICES=0 python3 "$HERE/export_lpe_i8.py" "$2" "$D" --layer b6.c2 --mode skew --images 4 --npe 63
    "$0" "$D" 63
    if "$0" "$D" 63 nowait; then echo "DIRECTED nowait mutant PASSED: the carry-wait guard is untested"; exit 1; fi
    R=$3/c1-race61
    CUDA_VISIBLE_DEVICES=0 python3 "$HERE/export_lpe_i8.py" "$2" "$R" --layer b6.c1 --mode worst --npe 61
    "$0" "$R" 61
    if "$0" "$R" 61 ackread; then echo "DIRECTED ackread mutant PASSED: the carry race is untested"; exit 1; fi
    echo "DIRECTED PASS (carry-wait: nominal passes, nowait mutant fails; carry race: nominal passes, ackread mutant fails)"; exit 0
fi
HERE=$(cd "$(dirname "$0")" && pwd); RTL=$HERE/../rtl
. "$HERE/win_src.sh"
VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}
DIR=$1; NPE=$2; MUT=${3:-}
WORK=${QB_TB_WORK:-/tmp/${USER:-$(id -un)}/qc18bacc/rd}/lpe_i8_npe$NPE${MUT:+_$MUT}
SRC=$RTL
mkdir -p "$WORK"
if [ -n "$MUT" ]; then
    SRC=$WORK/rtl
    mkdir -p "$SRC"
    cp "$RTL"/*.sv "$SRC"/
    case "$MUT" in
        shift)      sed -i 's/(18.sd1 << k)/(18'"'"'sd1 << (k + 3'"'"'d1))/' "$SRC/lpe_i8_acc.sv" ;;
        sign)       sed -i 's/-18.sd128/18'"'"'sd0/' "$SRC/lpe_i8_acc.sv" ;;
        sign_pos)   sed -i 's/-18.sd128/18'"'"'sd128/' "$SRC/lpe_i8_acc.sv" ;;
        merge_drop) sed -i 's/48.(\$signed(carry_in\[ACC_W\*i +: ACC_W\]))/48'"'"'d0/' "$SRC/lpe_i8_acc.sv" ;;
        merge_all)  sed -i 's/else if (first2 \&\& carry_rd)/else if (first2 \&\& MERGE)/' "$SRC/lpe_i8_acc.sv" ;;
        nowait)     sed -i 's/wire             wait_c   = .*/wire             wait_c   = 1'"'"'b0;/' "$SRC/lpe_i8_seq.sv" ;;
        ackread)    sed -i 's/assign carry_ack = s_take;/assign carry_ack = carry_rd;/' "$SRC/lpe_i8.sv" ;;
        *) echo "unknown mutant $MUT"; exit 2 ;;
    esac
    if diff -rq "$RTL" "$SRC" > /dev/null; then echo "mutant $MUT did not change the RTL"; exit 2; fi
fi
SIMSRC="$SRC/lpe_i8_seq.sv $SRC/lpe_mem.sv $SRC/lpe_sel.sv $SRC/lpe_i8_dsp.sv $SRC/lpe_i8_acc.sv $SRC/lpe_i8.sv $SRC/lpe_i8_chain.sv $HERE/dsp48e2_model.sv $(win_src "$SRC" "$HERE") $HERE/tb_lpe_i8.sv"
if [ ! -x "$WORK/obj/sim" ] || [ -n "$(find "$SRC" "$HERE/tb_lpe_i8.sv" "$HERE/tb_win_drv.sv" "$HERE/dsp48e2_model.sv" -newer "$WORK/obj/sim" -print -quit)" ]; then
    "$VL" --binary --timing -j 8 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNOPTFLAT --Mdir "$WORK/obj" -o sim -GNPE="$NPE" \
        --top-module tb_lpe_i8 $SIMSRC > "$WORK/build.log" 2>&1 || { tail -40 "$WORK/build.log"; exit 1; }
fi
LOG=$WORK/sim_$(basename "$DIR").log
"$WORK/obj/sim" +dir="$DIR" ${LPE_PLUSARGS:-} > "$LOG" 2>&1 || true
grep -E 'LPE_I8_TB|CYC|COUNT|MISMATCH|EXTRA|OVERWRITE|Error|error|Fatal' "$LOG" | head -40
grep -q 'LPE_I8_TB .* PASS' "$LOG" && ! grep -qE 'Error|Fatal' "$LOG"
