#!/usr/bin/env bash
# RTL simulation of the chip bench tb_qf_chip (Verilator 5.050 --binary), the RTL-sim script of
# fp16acc/fpga/qf_chip.design; contract in fp16acc/fpga/README.md, section "Contract of the bench and the RTL-sim script
# (qf_chip)".  Called by qc18bacc/fpga/run.sh rtlsim as
#   run_tb_qf_chip.sh <prog dir> <img dir 0> ... <img dir N-1>
# with QB_FPGA_SRCS (sources, file-list order), QB_FPGA_DEFS (defines NAME or NAME=value), QB_FPGA_TB (bench source),
# QB_FPGA_TB_TOP (tb_qf_chip), QB_FPGA_OUT (work dir: build products in <it>/obj*, logits files) and QB_FPGA_TAG.
# It compiles exactly those sources + the bench with those defines (never QBT_GLS), runs the bench with
# +prog= +n= +dir<i>= +out= +tag=, the simulator's output on stdout, and exits with the simulator's status.  A failing
# elaboration-time check ($error, $fatal) of a source fails the build (-Werror-USERERROR -Werror-USERFATAL).
# Options (environment):
#   QF_CHIP_RANDINIT=<seed>  build with --x-initial unique (separate obj_randinit dir) and run with
#                            +verilator+rand+reset+2 +verilator+seed+<seed>: every register and memory without a
#                            reset starts random
#   QF_CHIP_PLUS="<plusarg> ..."  more plusargs for the bench (e.g. +abort=5000, +plain)
set -eu
VL=${VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}
: "${QB_FPGA_SRCS:?}" "${QB_FPGA_TB:?}" "${QB_FPGA_TB_TOP:?}" "${QB_FPGA_OUT:?}" "${QB_FPGA_TAG?}"
[ $# -ge 2 ] || { echo "QF_CHIP_TB usage: run_tb_qf_chip.sh <prog dir> <img dir>..."; exit 1; }
defs=()
for d in ${QB_FPGA_DEFS:-}; do defs+=("+define+$d"); done
obj=$QB_FPGA_OUT/obj xf=() rf=()
if [ -n "${QF_CHIP_RANDINIT:-}" ]; then
    [[ $QF_CHIP_RANDINIT =~ ^[0-9]+$ ]] || { echo "QF_CHIP_TB QF_CHIP_RANDINIT=$QF_CHIP_RANDINIT: need a decimal seed"; exit 1; }
    obj=$QB_FPGA_OUT/obj_randinit xf=(--x-initial unique) rf=(+verilator+rand+reset+2 "+verilator+seed+$QF_CHIP_RANDINIT")
fi
# shellcheck disable=SC2086  # QB_FPGA_SRCS is a space separated list by contract
"$VL" --binary -j 8 -Wno-fatal -Werror-USERERROR -Werror-USERFATAL "${xf[@]}" "${defs[@]}" --Mdir "$obj" -o sim --top-module "$QB_FPGA_TB_TOP" \
    $QB_FPGA_SRCS "$QB_FPGA_TB" > "$QB_FPGA_OUT/build.log" 2>&1 ||
    { tail -n 20 "$QB_FPGA_OUT/build.log"; echo "QF_CHIP_TB build failed: $QB_FPGA_OUT/build.log"; exit 1; }
p=$1; shift
a=() i=0
for d in "$@"; do a+=("+dir$i=$d"); i=$((i + 1)); done
# shellcheck disable=SC2086  # QF_CHIP_PLUS: plusargs separated by spaces
exec "$obj/sim" "+prog=$p" "+n=$i" "${a[@]}" "+out=$QB_FPGA_OUT" "+tag=$QB_FPGA_TAG" "${rf[@]}" ${QF_CHIP_PLUS:-}
