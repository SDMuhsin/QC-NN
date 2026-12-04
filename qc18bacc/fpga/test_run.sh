#!/usr/bin/env bash
# Seeded-fault and known-good tests of the shell logic of run.sh and hw/tb/run_tb_chip.sh (fake vivado / vcs / verilator):
#   qc18bacc/fpga/test_run.sh [<qc18bacc root>]     default: the root of this script; another root (e.g. an older commit) runs
#                                                   the same cases against it: its seeded cases must fail there
# With QB_TEST_PROG=<prog dir> QB_TEST_IMG=<image dir> (vectors of export_top3.py) and Verilator also the real bench cases.
# Prints "ok" / "BAD" per case (expected exit status accept / refuse), exit status 0 = all ok.  Work dir: QB_TEST_WORK or mktemp.
set -u
ROOT=$(cd "${1:-$(dirname "$0")/..}" && pwd)
T=${QB_TEST_WORK:-$(mktemp -d)}; mkdir -p "$T/bin" "$T/tree/qc18bacc/asic/flow/synth" "$T/v/prog" "$T/v/img0" "$T/v/img1" "$T/v/img2"
cp -r "$ROOT/fpga" "$ROOT/hw" "$T/tree/qc18bacc/" && cp -r "$ROOT/asic/tech" "$T/tree/qc18bacc/asic/" && cp "$ROOT/asic/flow/synth/run.sh" "$T/tree/qc18bacc/asic/flow/synth/" || exit 1
Q=$T/tree/qc18bacc; RUN=$Q/fpga/run.sh; V=$T/v; nbad=0

cat > "$T/bin/vivado" << 'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do [ "$1" = -log ] && log=$2; shift; done
mkdir -p rpt
if [ "${STUB_FAIL:-}" = "$QB_FPGA_STEP" ]; then echo partial > rpt/route_new.rpt; exit 1; fi
case $QB_FPGA_STEP in
synth)   echo synth > synth.dcp; echo r > rpt/synth_x.rpt ;;
impl)    echo route > route.dcp; echo r > rpt/route_timing.rpt
         printf '%s\n' 'QB_FPGA_UNROUTED 0' 'QB_FPGA_ROUTE_ERRS 0' 'QB_FPGA_DRC_ERRS 0' 'QB_FPGA_LATCH route 0' 'QB_FPGA_BBOX route 0' \
             'QB_FPGA_WNS route 0.1' 'QB_FPGA_WHS route 0.1' "QB_FPGA_WPWS route ${STUB_WPWS:-4.3}" \
             "QB_FPGA_CHECK_TIMING route no_clock 0 unconstrained_internal_endpoints 0 loops 0 latch_loops 0 multiple_clock 0 no_input_delay 0 no_output_delay 0 partial_input_delay 168 partial_output_delay 0 ${STUB_CT:-}" > "$log" ;;
netlist) echo v > qb_chip_funcsim.v ;;
power)   echo p > rpt/power_x.rpt
         { echo 'QB_FPGA_POWER mode=vectorless total=1 dynamic=1 static=1 confidence=Medium matched=-'
           [ -z "$QB_FPGA_SAIF" ] || echo "QB_FPGA_POWER mode=saif total=1 dynamic=1 static=1 confidence=${STUB_CONF:-High} matched=${STUB_MATCH:-95/100}"; } > "$log" ;;
esac
echo "QB_FPGA_DONE $QB_FPGA_STEP" >> "$log"
EOF
cat > "$T/bin/vcs" << 'EOF'
#!/usr/bin/env bash
[ "$1" = -ID ] && exit 0
cat > simv << 'EOS'
#!/usr/bin/env bash
for a; do case $a in +n=*) n=${a#+n=} ;; +out=*) out=${a#+out=} ;; +tag=*) tag=${a#+tag=} ;; +vsaif=*) cp "$STUB_SAIF" "${a#+vsaif=}" ;; -l) ;; esac; done
echo "QB_CHIP_TB GLS images $n done $n err 0 timeout 0 extra_logits 0 PASS" > sim.log
for ((i = 0; i < n; i++)); do echo 1 > "${out:-.}/logits_img$i$tag.txt"; done
EOS
chmod +x simv
EOF
cat > "$T/bin/verilator" << 'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do [ "$1" = --Mdir ] && m=$2; shift; done
mkdir -p "$m" && cat > "$m/sim" << 'EOS'
#!/usr/bin/env bash
for a; do case $a in +n=*) n=${a#+n=} ;; +out=*) out=${a#+out=} ;; +tag=*) tag=${a#+tag=} ;; +dir*=*) d[${a%%=*}]=${a#*=} ;; esac; done
ok="QB_CHIP_TB images $n done $n err 0 PASS"
case ${STUB_SIM:-pass} in
pass)  echo "$ok" ;;
short) echo "QB_CHIP_TB images $n done $((n - 1)) err 0 PASS" ;;
rc1)   echo "$ok"; exit 1 ;;
many)  for ((i = 0; i < 20000; i++)); do echo "QB_CHIP noise $i"; done; echo "$ok" ;;
race)  echo "QB_CHIP_TB images $n done $n err 1 FAIL"; sleep 0.3; echo "$ok" > "$STUB_RACE_LOG" ;;
esac
for ((i = 0; i < n; i++)); do if [ -n "${out:-}" ]; then echo 1 > "$out/logits_img$i$tag.txt"; else echo 1 > "${d[+dir$i]}/logits_rtl$tag.txt"; fi; done
EOS
chmod +x "$m/sim"
EOF
chmod +x "$T/bin/"*
export PATH=$T/bin:$PATH VERILATOR=$T/bin/verilator XILINX_VIVADO=$T/none QB_TB_WORK=$T/tbwork

# t <name> <0 accept | 1 refuse> <command...>: the command's exit status (0 = accepted) must be as expected
t() {
    local n=$1 e=$2 rc; shift 2
    "$@" > "$T/last.out" 2>&1; rc=$?; [ $rc != 0 ] && rc=1
    if [ $rc = "$e" ]; then echo "ok  $n"; else echo "BAD $n: exit $rc, expected $e ($([ "$e" = 0 ] && echo accepted || echo refused)): $(tail -2 "$T/last.out" | tr '\n' '|')"; nbad=$((nbad + 1)); fi
}
absent() { local f; for f in "$@"; do [ ! -e "$f" ] || return 1; done; }     # none of the files exists
present() { local f; for f in "$@"; do [ -e "$f" ] || return 1; done; }
img() { echo "$V/prog" "$V/img0" "$V/img1" "$V/img2"; }

# ---- B1: provenance covers the content of the source files
D=$T/b1
t "B1 good: synth"          0 "$RUN" synth "$D" xcstub 10
t "B1 good: sim"            0 "$RUN" sim "$D" $(img)
t "B1 good: impl"           0 "$RUN" impl "$D" 10
t "B1 good: power"          0 "$RUN" power "$D" "$D/route.dcp" 10
t "B1 good: rtlsim"         0 "$RUN" rtlsim "$D" $(img)
cp "$Q/hw/rtl/qb_chip.sv" "$T/qb_chip.sv.good"; echo '// deployed commit B' >> "$Q/hw/rtl/qb_chip.sv"
t "B1 seeded: sim, source content changed"    1 "$RUN" sim "$D" $(img)
t "B1 seeded: power, source content changed"  1 "$RUN" power "$D" "$D/route.dcp" 10
t "B1 seeded: rtlsim, source content changed" 1 "$RUN" rtlsim "$D" $(img)
cp "$T/qb_chip.sv.good" "$Q/hw/rtl/qb_chip.sv"
t "B1 good: sim, sources restored"            0 "$RUN" sim "$D" $(img)
t "B1 good: power, sources restored"          0 "$RUN" power "$D" "$D/route.dcp" 10

# ---- B2 / L10: rtlsim needs >= 1 image, the bench's count, exit status 0 and its PASS line
D=$T/b2
t "B2 seeded: rtlsim 0 images"       1 "$RUN" rtlsim "$D" "$V/prog"
t "B2 good: rtlsim 1 image"          0 "$RUN" rtlsim "$D" "$V/prog" "$V/img0"
t "B2 seeded: PASS line, 1 of 3 images done"  1 env STUB_SIM=short "$RUN" rtlsim "$D" $(img)
t "L10 seeded: PASS line, exit status 1"      1 env STUB_SIM=rc1 "$RUN" rtlsim "$D" $(img)
t "L10 good: 20000 log lines (head / SIGPIPE)" 0 env STUB_SIM=many "$RUN" rtlsim "$D" $(img)

# ---- B3: outputs under <dir> only; the legacy call (no QBT_OUT) keeps the prog / image locations
D=$T/b3
t "B3 seeded: another run overwrites prog/../sim_chip_fpga_rtl.log" 1 env STUB_SIM=race STUB_RACE_LOG="$V/sim_chip_fpga_rtl.log" "$RUN" rtlsim "$D" $(img)
rm -f "$V/sim_chip_fpga_rtl.log"
t "B3 good: rtlsim"                  0 "$RUN" rtlsim "$D" $(img)
t "B3 good: rtlsim outputs in <dir>/rtlsim only" 0 present "$D/rtlsim/sim_chip_fpga_rtl.log" "$D/rtlsim/logits_img2_fpga_rtl.txt"
t "B3 good: rtlsim wrote nothing to prog / image dirs" 0 absent "$V/sim_chip_fpga_rtl.log" "$V/img0/logits_rtl_fpga_rtl.txt"
t "B3 good: sim outputs in <dir>/vcs only" 0 present "$T/b1/vcs/logits_img0_fpga_net.txt"
t "B3 good: sim wrote nothing to image dirs" 0 absent "$V/img0/logits_rtl_fpga_net.txt"
t "B3 good: legacy run_tb_chip.sh run"  0 bash -c "export QB_TB_WORK=$T/tbl; '$Q/hw/tb/run_tb_chip.sh' build && '$Q/hw/tb/run_tb_chip.sh' run '$V/prog' '$V/img0'"
t "B3 good: legacy outputs next to prog / image" 0 present "$V/sim_chip.log" "$V/img0/logits_rtl.txt"

# ---- L8: stale outputs of later steps
D=$T/l8; mkdir -p "$D/rpt"; touch "$D/impl.log" "$D/rpt/route_old.rpt" "$D/rpt/power_old.rpt" "$D/power.saif" "$D/power.log" "$D/place.dcp"
t "L8 good: synth"                   0 "$RUN" synth "$D" xcstub 10
t "L8 synth deletes stale impl / power outputs" 0 absent "$D/impl.log" "$D/rpt/route_old.rpt" "$D/rpt/power_old.rpt" "$D/power.saif" "$D/power.log" "$D/place.dcp"
mkdir -p "$D/rpt"; touch "$D/rpt/route_old.rpt"
t "L8 seeded: impl fails"            1 env STUB_FAIL=impl "$RUN" impl "$D" 10
t "L8 failed impl leaves no rpt/route_old.rpt of an older run" 0 absent "$D/rpt/route_old.rpt"
t "L8 good: impl"                    0 "$RUN" impl "$D" 10
touch "$D/power.saif"
t "L8 good: vectorless power"        0 "$RUN" power "$D" "$D/route.dcp" 10
t "L8 vectorless power deletes a stale power.saif" 0 absent "$D/power.saif"

# ---- F20 B1: impl needs a synth of the sources of this tree
D=$T/f1
t "F20 B1 good: synth"                0 "$RUN" synth "$D" xcstub 10
t "F20 B1 good: impl, same sources"   0 "$RUN" impl "$D" 10
echo '// deployed commit B' >> "$Q/hw/rtl/qb_chip.sv"
t "F20 B1 seeded: impl, sources deployed after synth" 1 "$RUN" impl "$D" 10
cp "$T/qb_chip.sv.good" "$Q/hw/rtl/qb_chip.sv"
t "F20 B1 good: impl, sources restored" 0 "$RUN" impl "$D" 10

# ---- F20 B2: a run.sh of another tree compares ITS sources (not the paths in <dir>/srcs.tcl)
rm -rf "$T/tree2"; cp -a "$T/tree" "$T/tree2"; echo '// tree 2' >> "$T/tree2/qc18bacc/hw/rtl/qb_chip.sv"; RUN2=$T/tree2/qc18bacc/fpga/run.sh
t "F20 B2 seeded: tree 2 sim on the dir of tree 1"   1 "$RUN2" sim "$D" $(img)
t "F20 B2 seeded: tree 2 impl on the dir of tree 1"  1 "$RUN2" impl "$D" 10
t "F20 B2 seeded: tree 2 power on the dir of tree 1" 1 "$RUN2" power "$D" "$D/route.dcp" 10
t "F20 B2 good: tree 1 sim"                          0 "$RUN" sim "$D" $(img)
t "F20 B2 good: tree 1 power"                        0 "$RUN" power "$D" "$D/route.dcp" 10

# ---- F20 L1: stale outputs
D=$T/f3; mkdir -p "$D/vcs" "$D/xsim" "$D/rtlsim" "$D/rpt"
touch "$D/vcs/sim.log" "$D/vcs/logits_img0_fpga_net.txt" "$D/xsim/sim.log" "$D/rtlsim/sim_chip_fpga_rtl.log" "$D/rtlsim/logits_img0_fpga_rtl.txt" \
      "$D/qb_chip_funcsim.v" "$D/qb_chip_funcsim.v.src" "$D/keep.txt"
t "F20 L1 good: synth"                0 "$RUN" synth "$D" xcstub 10
t "F20 L1 synth deletes the sim / rtlsim outputs" 0 absent "$D/vcs" "$D/xsim" "$D/rtlsim/sim_chip_fpga_rtl.log" "$D/rtlsim/logits_img0_fpga_rtl.txt" "$D/qb_chip_funcsim.v" "$D/qb_chip_funcsim.v.src"
t "F20 L1 good: synth keeps other files" 0 present "$D/keep.txt"
touch "$D/power.log" "$D/rpt/power_old.rpt" "$D/power.saif"
t "F20 L1 good: impl"                 0 "$RUN" impl "$D" 10
t "F20 L1 impl deletes the power outputs of the previous route" 0 absent "$D/power.log" "$D/rpt/power_old.rpt" "$D/power.saif"
t "F20 L1 good: impl keeps synth outputs" 0 present "$D/synth.dcp" "$D/srcs.tcl" "$D/keep.txt"

# ---- F20 L2: the impl gate covers the other check_timing categories and the pulse width
D=$T/f4
t "F20 L2 good: synth"                0 "$RUN" synth "$D" xcstub 10
for c in loops latch_loops multiple_clock no_input_delay no_output_delay partial_output_delay; do
    t "F20 L2 seeded: check_timing $c 3" 1 env STUB_CT="$c 3" "$RUN" impl "$D" 10
done
t "F20 L2 seeded: WPWS -0.1"          1 env STUB_WPWS=-0.1 "$RUN" impl "$D" 10
t "F20 L2 good: all 0, partial_input_delay 168, WPWS +4.3" 0 "$RUN" impl "$D" 10

# ---- F20 L3: SAIF power needs confidence High and >= 90 % of the nets matched; vectorless is not gated
D=$T/f5; S=$T/f5.saif; export STUB_SAIF=$T/f5.in.saif
printf '%s\n' '(SAIFILE' '(DIRECTION "backward")' '(TIMESCALE 1 us)' '(DURATION 100)' '(INSTANCE tb_qb_chip' ' (INSTANCE dut' '  (NET' '   (clk' '    (T0 50) (T1 50) (TX 0) (TZ 0) (TB 0) (TC 10) (IG 0)' '   )' '  )' ' )' ')' ')' > "$STUB_SAIF"
t "F20 L3 good: synth"                0 "$RUN" synth "$D" xcstub 10
t "F20 L3 good: impl"                 0 "$RUN" impl "$D" 10
t "F20 L3 good: sim with SAIF"        0 env QB_FPGA_SAIF="$S" "$RUN" sim "$D" $(img)
t "F20 L3 good: SAIF power, High 95 %" 0 "$RUN" power "$D" "$D/route.dcp" 10 "$S"
t "F20 L3 seeded: SAIF power, confidence Medium" 1 env STUB_CONF=Medium "$RUN" power "$D" "$D/route.dcp" 10 "$S"
t "F20 L3 seeded: SAIF power, 89 % matched"      1 env STUB_MATCH=89/100 "$RUN" power "$D" "$D/route.dcp" 10 "$S"
t "F20 L3 failed gate prints no QB_FPGA_DONE power" 1 bash -c "STUB_CONF=Low '$RUN' power '$D' '$D/route.dcp' 10 '$S' | grep -q '^QB_FPGA_DONE power'"
t "F20 L3 good: vectorless power, not gated"      0 env STUB_CONF=Low "$RUN" power "$D" "$D/route.dcp" 10

# ---- F20 L4: rtlsim refuses a synth.dcp without synth.dcp.src
D=$T/f6
t "F20 L4 good: synth"                0 "$RUN" synth "$D" xcstub 10
rm "$D/synth.dcp.src"
t "F20 L4 seeded: rtlsim, synth.dcp without synth.dcp.src" 1 "$RUN" rtlsim "$D" $(img)
rm "$D/synth.dcp"
t "F20 L4 good: rtlsim, neither synth.dcp nor its .src" 0 "$RUN" rtlsim "$D" $(img)

# ---- B2 / L4 of the real bench (Verilator, real vectors): the same image streamed 3 times
if [ -n "${QB_TEST_PROG:-}" ] && [ -x "${QB_TEST_VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}" ]; then
    export VERILATOR=${QB_TEST_VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}; unset STUB_SIM
    P=$QB_TEST_PROG; I=$QB_TEST_IMG; D=$T/real; mkdir -p "$T/nosched"; ln -sf "$I/img.txt" "$I/logits.txt" "$T/nosched/"
    t "real good: rtlsim 3 images"                  0 "$RUN" rtlsim "$D" "$P" "$I" "$I" "$I"
    t "real B2 seeded: rtlsim 0 images"             1 "$RUN" rtlsim "$D" "$P"
    t "real L4 seeded: image dir without sched.txt" 1 "$RUN" rtlsim "$D" "$P" "$T/nosched"
fi
echo "failed cases: $nbad"; [ $nbad = 0 ]
