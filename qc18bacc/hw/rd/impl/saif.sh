#!/bin/bash
# Build host: SAIF of the routed chip over a steady-state window of back-to-back images, for report_power (launch.sh -D ... -S).
#   bash src/qc18bacc/hw/rd/impl/saif.sh -w WORK -d DCP -v VECDIR [-k FROM] [-n N] [-i IMAGES] [-p PERIOD_NS] [-t THREADS]
# Functional (zero-delay) netlist of the routed DCP (funcsim.tcl) + glbl + UNISIM models, simulated by VCS with the chip bench (tb/tb_chip.sv,
# +define+RD_GLS+RD_VSAIF: ports only) at a 1 us time unit (glbl's 100 ns power-on GSR ends before the first clock edge).  The bench loads the
# program, streams the first IMAGES images of VECDIR (gen_chip.py vectors; default FROM + N + 10, so the input stays busy through the window)
# back to back, writes the SAIF of tb_chip/dut over [logits of image FROM done, logits of image FROM + N done) (default 8, 8) and runs on to
# the last image: PASS needs the CHIP_VSAIF line and CHIP_TB PASS (every image's class equal, err low).  saif_scale.py rescales the SAIF to
# PERIOD_NS (default 7) -> WORK/win.saif + win.saif.xnets (read_saif -strip_path tb_chip/dut).  -t THREADS > 1: VCS -fgp (no faster here).
# Writes WORK/{funcsim.log, rd_chip_funcsim.v, vcs/, sim.log, raw.saif, win.saif, win.saif.xnets, saif_status.txt}; last status line
# RD_SAIF PASS ... or RD_SAIF FAIL ...
set -u
IMPL=$(cd "$(dirname "$0")" && pwd); TB=$IMPL/../tb
WORK= VEC= DCP= K=8 N=8 IMG= PERIOD=7 THREADS=1
usage() { sed -n 2,11p "$0"; exit 2; }
while getopts "w:v:d:k:n:i:p:t:" o; do
    case $o in w) WORK=$OPTARG ;; v) VEC=$OPTARG ;; d) DCP=$OPTARG ;; k) K=$OPTARG ;; n) N=$OPTARG ;; i) IMG=$OPTARG ;; p) PERIOD=$OPTARG ;;
               t) THREADS=$OPTARG ;; *) usage ;; esac
done
[ -n "$WORK" ] && [ -f "$VEC/meta.txt" ] && [ -f "$DCP" ] || usage
IMG=${IMG:-$((K + N + 10))}
mkdir -p "$WORK/vcs" && cd "$WORK" && WORK=$(pwd) || exit 1
VEC=$(cd "$VEC" && pwd); DCP=$(realpath "$DCP")
. "$IMPL/site.cfg"
set +u; source "$VIVADO_SETTINGS"; set -u
export XILINXD_LICENSE_FILE VCS_HOME SNPSLMD_LICENSE_FILE VCS_TARGET_ARCH=amd64 PATH=$VCS_HOME/bin:$PATH
st() { echo "$(date '+%F %T') $*" | tee -a "$WORK/saif_status.txt"; }
die() { st "RD_SAIF FAIL $*"; exit 1; }
st "start dcp $DCP vec $VEC images $IMG window $K+$N period $PERIOD threads $THREADS"
FGP=(); RUNO=()
if [ "$THREADS" -gt 1 ]; then FGP=(-fgp); RUNO=(-fgp=num_threads:$THREADS); fi
vivado -mode batch -nojournal -log funcsim.log -source "$IMPL/funcsim.tcl" -tclargs "$DCP" rd_chip_funcsim.v > /dev/null 2>&1 || die "funcsim.tcl (funcsim.log)"
st "$(grep -m1 '^RD_FUNCSIM' funcsim.log)"
nn=$(grep -c '(null)' rd_chip_funcsim.v); [ "$nn" = 0 ] || die "$nn (null) names in the netlist"
cd vcs || exit 1
st "vcs compile"
# the bench first: -timescale applies only to the files before the netlist's `timescale 1 ps (else the bench clock is 10 ps and glbl's
# 100 ns GSR swallows the reset and the program)
vcs -full64 -sverilog -timescale=1us/1ps +define+RD_GLS+RD_VSAIF "$TB/tb_chip.sv" "$WORK/rd_chip_funcsim.v" "$XILINX_VIVADO/data/verilog/src/glbl.v" \
    -y "$XILINX_VIVADO/data/verilog/src/unisims" +libext+.v -top tb_chip -top glbl +nospecify +notimingcheck -j8 "${FGP[@]}" -o simv -l vcs.log \
    > /dev/null 2>&1 || { grep -m 20 -A 3 'Error-' vcs.log; die "vcs compile (vcs/vcs.log)"; }
st "simulate"
./simv "${RUNO[@]}" +dir="$VEC" +images="$IMG" +vsaif="$WORK/raw.saif" +vsaif_from="$K" +vsaif_n="$N" > ../sim.log 2>&1
cd .. || exit 1
v=$(grep -m1 '^CHIP_VSAIF' sim.log) || die "no CHIP_VSAIF line in sim.log"
st "$v"
st "$(grep -m1 '^CHIP_TB images' sim.log)"
grep -q 'CLASS MISMATCH' sim.log && die "class mismatch (sim.log)"
grep -qx 'CHIP_TB PASS' sim.log || die "no CHIP_TB PASS (sim.log)"
r=$(python3 -B "$IMPL/saif_scale.py" raw.saif win.saif "$PERIOD") || die "$r"
st "$r"
st "RD_SAIF PASS $WORK/win.saif md5 $(md5sum win.saif | cut -c1-32) strip tb_chip/dut"
