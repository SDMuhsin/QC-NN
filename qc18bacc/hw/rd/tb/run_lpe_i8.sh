#!/usr/bin/env bash
# Verilator bench of lpe_i8_chain (tb_lpe_i8.sv) on the vectors of export_lpe_i8.py:
#   qc18bacc/hw/rd/tb/run_lpe_i8.sh <vector dir> <npe> [mutant]   builds the simulator for NPE = <npe> (once) and runs it; exit status 0 = PASS
# mutant (seeded RTL fault, applied to a scratch copy of the RTL; the bench must FAIL): shift (wrong plane shift), sign (sign plane dropped),
#   sign_pos (sign plane added with the wrong sign), merge_drop (carry of the next PE not added), merge_all (carry added at every segment start),
#   nowait (the lead-out segment does not wait for the next PE's lead-in sum).
#   run_lpe_i8.sh --directed <best.pt> <scratch dir>   exports the directed carry-wait vectors and checks nominal PASS / nowait FAIL.
# Environment: QB_TB_WORK (build dir root, default /tmp/$USER/qc18bacc/rd), VERILATOR, LPE_PLUSARGS.
set -eu
if [ "${1:-}" = "--directed" ]; then   # run_lpe_i8.sh --directed <best.pt> <scratch dir>: carry-wait race (b6.c2 on 63 PEs, chunk 0 empty, others dense): nominal PASS, nowait FAIL
    D=$3/c2-skew63
    CUDA_VISIBLE_DEVICES=0 python3 "$(dirname "$0")/export_lpe_i8.py" "$2" "$D" --layer b6.c2 --mode skew --images 4 --npe 63
    "$0" "$D" 63
    if "$0" "$D" 63 nowait; then echo "DIRECTED nowait mutant PASSED: the carry-wait guard is untested"; exit 1; fi
    echo "DIRECTED PASS (nominal passes, nowait mutant fails)"; exit 0
fi
HERE=$(cd "$(dirname "$0")" && pwd); RTL=$HERE/../rtl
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
        shift)      sed -i 's/(9.sd1 << k)/(9'"'"'sd1 << (k + 3'"'"'d1))/' "$SRC/lpe_i8_acc.sv" ;;
        sign)       sed -i 's/-9.sd128/9'"'"'sd0/' "$SRC/lpe_i8_acc.sv" ;;
        sign_pos)   sed -i 's/-9.sd128/9'"'"'sd128/' "$SRC/lpe_i8_acc.sv" ;;
        merge_drop) sed -i 's/\$signed(carry_in\[ACC_W\*i +: ACC_W\])/'"'"'0/' "$SRC/lpe_i8_acc.sv" ;;
        merge_all)  sed -i 's/MERGE && cm2 ? /MERGE ? /' "$SRC/lpe_i8_acc.sv" ;;
        nowait)     sed -i 's/wire             wait_c   = .*/wire             wait_c   = 1'"'"'b0;/' "$SRC/lpe_i8_seq.sv" ;;
        *) echo "unknown mutant $MUT"; exit 2 ;;
    esac
    if diff -rq "$RTL" "$SRC" > /dev/null; then echo "mutant $MUT did not change the RTL"; exit 2; fi
fi
if [ ! -x "$WORK/obj/sim" ] || [ -n "$(find "$SRC" "$HERE/tb_lpe_i8.sv" -newer "$WORK/obj/sim" -print -quit)" ]; then
    "$VL" --binary --timing -j 8 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNOPTFLAT --Mdir "$WORK/obj" -o sim -GNPE="$NPE" \
        --top-module tb_lpe_i8 "$SRC/lpe_i8_seq.sv" "$SRC/lpe_mem.sv" "$SRC/lpe_sel.sv" "$SRC/lpe_i8_acc.sv" "$SRC/lpe_i8.sv" \
        "$SRC/lpe_i8_chain.sv" "$HERE/tb_lpe_i8.sv" > "$WORK/build.log" 2>&1 || { tail -40 "$WORK/build.log"; exit 1; }
fi
LOG=$WORK/sim_$(basename "$DIR").log
"$WORK/obj/sim" +dir="$DIR" ${LPE_PLUSARGS:-} | tee "$LOG" | grep -E 'LPE_I8_TB|CYC|COUNT|MISMATCH|EXTRA|OVERWRITE|Error|error|Fatal'
grep -q 'LPE_I8_TB .* PASS' "$LOG"
