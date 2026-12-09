#!/usr/bin/env bash
# Seeded-fault and known-good tests of the shell logic of run.sh and hw/tb/run_tb_chip.sh (fake vivado / vcs / verilator):
#   qc18bacc/fpga/test_run.sh [<qc18bacc root>]     default: the root of this script; another root (e.g. an older commit) runs
#                                                   the same cases against it: its seeded cases must fail there
# With QB_TEST_PROG=<prog dir> QB_TEST_IMGS="<image dir> <image dir> <image dir>" (>= 3 distinct images; vectors of export_top3.py)
# and Verilator also the real bench cases: the bench's own distinct-images check (equal img.txt words or equal logits.txt,
# tb_qb_chip.sv) is tested there; the stub bench / simv only emit its PASS token ("distinct <N>"), STUB_SIM=old / STUB_VCS=old
# emit the line of a bench without it (run.sh refuses it).  The DES cases run a second design (QB_FPGA_DESIGN) built from stub
# files in the work dir; the BLK cases run blocksim with the real fp16acc qf_pe description, bench, run script and generator;
# the VEC cases run the sealed-vector steps with a stub python export (python3, no torch) in the work dir's tree root.
# Prints "ok" / "BAD" per case (expected exit status accept / refuse), exit status 0 = all ok.  Work dir: QB_TEST_WORK or mktemp.
set -u
ROOT=$(cd "${1:-$(dirname "$0")/..}" && pwd)
T=${QB_TEST_WORK:-$(mktemp -d)}; mkdir -p "$T/bin" "$T/tree/qc18bacc/asic/flow/synth" "$T/v/prog" "$T/v/img0" "$T/v/img1" "$T/v/img2"
cp -r "$ROOT/fpga" "$ROOT/hw" "$T/tree/qc18bacc/" && cp -r "$ROOT/asic/tech" "$T/tree/qc18bacc/asic/" && cp "$ROOT/asic/flow/synth/run.sh" "$T/tree/qc18bacc/asic/flow/synth/" || exit 1
Q=$T/tree/qc18bacc; RUN=$Q/fpga/run.sh; V=$T/v; nbad=0
for i in 0 1 2; do printf 'a%d\nB%d\n' $i $i > "$V/img$i/img.txt"; done        # stub vectors (the stubs read no image)

cat > "$T/bin/vivado" << 'EOF'
#!/usr/bin/env bash
[ "$1" = -version ] && { echo "Vivado v${STUB_VIVADO_VER:-2024.2} (64-bit)"; exit 0; }
while [ $# -gt 0 ]; do [ "$1" = -log ] && log=$2; shift; done
mkdir -p rpt
if [ "${STUB_FAIL:-}" = "$QB_FPGA_STEP" ]; then echo partial > rpt/route_new.rpt; exit 1; fi
case $QB_FPGA_STEP in
synth)   echo "synth $QB_FPGA_PART ${QB_FPGA_TOP:-qb_chip}" > synth.dcp; echo r > rpt/synth_x.rpt ;;
impl)    echo "route ${STUB_ROUTE:-1}" > route.dcp; echo r > rpt/route_timing.rpt
         printf '%s\n' 'QB_FPGA_UNROUTED 0' 'QB_FPGA_ROUTE_ERRS 0' 'QB_FPGA_DRC_ERRS 0' 'QB_FPGA_LATCH route 0' 'QB_FPGA_BBOX route 0' \
             'QB_FPGA_WNS route 0.1' 'QB_FPGA_WHS route 0.1' "QB_FPGA_WPWS route ${STUB_WPWS:-4.3}" \
             "QB_FPGA_CHECK_TIMING route no_clock 0 constant_clock 0 pulse_width_clock 0 unconstrained_internal_endpoints 0 loops 0 latch_loops 0 multiple_clock 0 generated_clocks 0 no_input_delay 0 no_output_delay 0 partial_input_delay 168 partial_output_delay 0 ${STUB_CT:-}" > "$log" ;;
netlist) pre=${STUB_NULL_PRE:-\\}; { echo v; cat route.dcp; [ -z "${STUB_NULL:-}" ] || printf '%s\n' "wire ${pre}(null)[0].b_nx[9].nx ;" "wire ${pre}(null)[1].b_nx[0].nx ;"; } > "${QB_FPGA_NAME:-qb_chip}_funcsim.v" ;;
power)   echo p > rpt/power_x.rpt
         { echo 'QB_FPGA_POWER mode=vectorless total=1 dynamic=1 static=1 confidence=Medium matched=-'
           [ -z "$QB_FPGA_SAIF" ] || echo "QB_FPGA_POWER mode=saif total=1 dynamic=1 static=1 confidence=${STUB_CONF:-High} matched=${STUB_MATCH:-95/100}"; } > "$log" ;;
esac
echo "QB_FPGA_DONE $QB_FPGA_STEP" >> "$log"
EOF
cat > "$T/bin/vcs" << 'EOF'
#!/usr/bin/env bash
[ "$1" = -ID ] && exit 0
[ -z "${STUB_VCS_ARGS:-}" ] || echo "$*" >> "$STUB_VCS_ARGS"      # the argument list of each compile
# the bench top (-top other than glbl) for simv; the bench source and the netlist must exist
for a; do [ "${p:-}" = -top ] && [ "$a" != glbl ] && echo "$a" > simv.top; case $a in *.sv|*_funcsim.v) [ -f "$a" ] || exit 1 ;; esac; p=$a; done
cat > simv << 'EOS'
#!/usr/bin/env bash
# output on stdout (run.sh's runner appends it to sim.log).  Bench top tb_qf_pe (the PE block bench): +cfg prints its QF_PE_CFG
# line (STUB_PE=cfgrc: exit status 1); on its vectors (+stim= +exp=, both non-empty) the line of STUB_PE: pass, rtl (the RTL-mode
# line), tag (another tag), fail (FAIL, exit status 1), rc1 (PASS, exit status 1).  Other tops: the PASS line of the bench top
# tb_<x>: tag <X>_TB (STUB_TAG: another), distinct STUB_DIST (default n); SAIF nested in that top
top=$(cat simv.top)
[ -z "${STUB_ARGS:-}" ] || echo "$*" >> "$STUB_ARGS"      # the argument list of each run
[ -z "${STUB_SIM_HOOK:-}" ] || bash -c "$STUB_SIM_HOOK"   # a command run while "simulating"
if [ "$top" = tb_qf_pe ]; then
    for a; do case $a in +cfg) echo "QF_PE_CFG kb 9 mw 40 acc_w 52 npe 2 lat 5"; [ "${STUB_PE:-}" != cfgrc ]; exit ;; +stim=*) st=${a#+stim=} ;; +exp=*) ex=${a#+exp=} ;; esac; done
    [ -s "$st" ] && [ -s "$ex" ] || { echo "QF_PE_TB no vectors"; exit 1; }
    v=$(wc -l < "$st")
    case ${STUB_PE:-pass} in
    pass|cfgrc) echo "QF_PE_TB GLS vectors $v checks 64 err 0 PASS" ;;
    rtl)  echo "QF_PE_TB vectors $v checks 64 err 0 PASS" ;;
    tag)  echo "QB_PE_TB GLS vectors $v checks 64 err 0 PASS" ;;
    fail) echo "QF_PE_TB GLS vectors $v checks 64 err 3 FAIL"; exit 1 ;;
    rc1)  echo "QF_PE_TB GLS vectors $v checks 64 err 0 PASS"; exit 1 ;;
    esac
    exit 0
fi
tag=${STUB_TAG:-$(tr a-z A-Z <<< "${top#tb_}")_TB}
for a; do case $a in +n=*) n=${a#+n=} ;; +out=*) out=${a#+out=} ;; +tag=*) tag_f=${a#+tag=} ;; +vsaif=*) sed "s/tb_qb_chip/$top/" "$STUB_SAIF" > "${a#+vsaif=}" ;; esac; done
d=" distinct ${STUB_DIST:-$n}"; [ -z "$STUB_VCS_OLD" ] || d=
echo "$tag GLS images $n done $n err 0 timeout 0 extra_logits 0$d (logits, intervals; no internal taps) PASS"
for ((i = 0; i < n; i++)); do echo 1 > "${out:-.}/logits_img$i$tag_f.txt"; done
EOS
chmod +x simv
EOF
cat > "$T/bin/verilator" << 'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do [ "$1" = --Mdir ] && m=$2; shift; done
mkdir -p "$m" && cat > "$m/sim" << 'EOS'
#!/usr/bin/env bash
for a; do case $a in +n=*) n=${a#+n=} ;; +out=*) out=${a#+out=} ;; +tag=*) tag=${a#+tag=} ;; +dir*=*) d[${a%%=*}]=${a#*=} ;; esac; done
ok="QB_CHIP_TB images $n done $n err 0 distinct $n PASS"
case ${STUB_SIM:-pass} in
pass)  echo "$ok" ;;
short) echo "QB_CHIP_TB images $n done $((n - 1)) err 0 distinct $n PASS" ;;
old)   echo "QB_CHIP_TB images $n done $n err 0 PASS" ;;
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
t "B1 good: impl"           0 "$RUN" impl "$D" 10
t "B1 good: sim"            0 "$RUN" sim "$D" $(img)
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

# ---- F22 B1: the bench's distinct-images token ("distinct <N>") is required by rtlsim, sim and the verdict: an older bench is refused
D=$T/f22b1
t "F22 B1 good: synth"                                     0 "$RUN" synth "$D" xcstub 10
t "F22 B1 good: impl"                                      0 "$RUN" impl "$D" 10
t "F22 B1 good: rtlsim, 3 images (PASS line with distinct 3)" 0 "$RUN" rtlsim "$D" "$V/prog" "$V/img0" "$V/img1" "$V/img2"
t "F22 B1 seeded: rtlsim, bench without the distinct token" 1 env STUB_SIM=old "$RUN" rtlsim "$D" "$V/prog" "$V/img0" "$V/img1" "$V/img2"
t "F22 B1 good: sim, 3 images (GLS PASS line with distinct 3)" 0 "$RUN" sim "$D" "$V/prog" "$V/img0" "$V/img1" "$V/img2"
t "F22 B1 seeded: sim, bench without the distinct token"   1 env STUB_VCS_OLD=1 "$RUN" sim "$D" "$V/prog" "$V/img0" "$V/img1" "$V/img2"
t "F22 B1 seeded: sim with SAIF, bench without the token"  1 env STUB_VCS_OLD=1 QB_FPGA_SAIF="$D/b1.saif" "$RUN" sim "$D" "$V/prog" "$V/img0" "$V/img1" "$V/img2"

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
t "F20 B2 good: tree 1 impl (the refused impl deleted the route)" 0 "$RUN" impl "$D" 10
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
for c in constant_clock pulse_width_clock generated_clocks unexpandable_clocks; do
    t "F22 L5 seeded: check_timing $c 3" 1 env STUB_CT="$c 3" "$RUN" impl "$D" 10
done
t "F22 L5 good: unexpandable_clocks 0 listed" 0 env STUB_CT="unexpandable_clocks 0" "$RUN" impl "$D" 10
t "F22 L5 good: unexpandable_clocks not listed (Vivado 2024.2)" 0 "$RUN" impl "$D" 10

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

# ---- F21: one provenance key (content of every tree file the flow / bench read, part, period, Vivado version, tree path)
D=$T/k1; S=$T/k1.saif
good_run() {     # synth (unless $1 = -), impl, sim with SAIF, SAIF power, check on $D
    [ "${1:-}" = - ] || t "F21 good: synth"   0 "$RUN" synth "$D" xcstub 10
    t "F21 good: impl"                        0 "$RUN" impl "$D" 10
    t "F21 good: sim with SAIF"               0 env QB_FPGA_SAIF="$S" "$RUN" sim "$D" $(img)
    t "F21 good: SAIF power"                  0 "$RUN" power "$D" "$D/route.dcp" 10 "$S"
    t "F21 good: check of every record"       0 "$RUN" check "$D"
}
good_run
for f in fpga/flow.tcl fpga/clk.xdc hw/tb/tb_qb_chip.sv asic/flow/synth/run.sh asic/tech/qb_chip_tech_r5e.f; do
    cp "$Q/$f" "$T/keep"; case $f in *.sv|*.f) echo '// changed' ;; *) echo '# changed' ;; esac >> "$Q/$f"
    t "F21 seeded: $f changed after synth: check"  1 "$RUN" check "$D"
    t "F21 seeded: $f changed after synth: sim"    1 "$RUN" sim "$D" $(img)
    t "F21 refused sim leaves no sim.log / logits" 0 absent "$D/vcs/sim.log" "$D/vcs/logits_img0_fpga_net.txt"
    t "F21 seeded: $f changed after synth: power"  1 "$RUN" power "$D" "$D/route.dcp" 10 "$S"
    t "F21 refused power leaves no power evidence" 0 absent "$D/power.log" "$D/power.src" "$D/rpt/power_x.rpt"
    t "F21 seeded: $f changed after synth: impl"   1 "$RUN" impl "$D" 10
    cp "$T/keep" "$Q/$f"
    good_run -
done
echo x > "$Q/unrelated.txt"
t "F21 good: a tree file the flow does not read changed: check" 0 "$RUN" check "$D"
t "F21 seeded: Vivado version changed: impl"  1 env STUB_VIVADO_VER=2025.1 "$RUN" impl "$D" 10
good_run -
t "F21 seeded: Vivado version changed: sim"   1 env STUB_VIVADO_VER=2025.1 "$RUN" sim "$D" $(img)
t "F21 seeded: Vivado version changed: power" 1 env STUB_VIVADO_VER=2025.1 "$RUN" power "$D" "$D/route.dcp" 10 "$S"
good_run -
sed -i 's/^part xcstub$/part xcother/' "$D/synth.dcp.src"
t "F21 seeded: synth.dcp.src claims another part: sim"  1 "$RUN" sim "$D" $(img)
t "F21 seeded: synth.dcp.src claims another part: impl" 1 "$RUN" impl "$D" 10
good_run
sed -i 's/^period 10$/period 12/' "$D/route.dcp.src"
t "F21 seeded: route.dcp.src claims another period: power" 1 "$RUN" power "$D" "$D/route.dcp" 10
good_run
mkdir -p "$T/k1.keep"; cp -r "$D/power.log" "$D/power.src" "$D/rpt" "$T/k1.keep/"
t "F21 good: re-impl (new route.dcp)"          0 env STUB_ROUTE=2 "$RUN" impl "$D" 10
t "F21 re-impl deletes the power evidence of the old route" 0 absent "$D/power.log" "$D/power.src" "$D/rpt/power_x.rpt"
cp -r "$T/k1.keep/"* "$D/"
t "F21 seeded: power evidence of the old route restored: check" 1 "$RUN" check "$D"
rm -rf "$T/tree3"; cp -a "$T/tree" "$T/tree3"
t "F21 seeded: identical tree at another path: sim" 1 "$T/tree3/qc18bacc/fpga/run.sh" sim "$D" $(img)
t "F21 seeded: srcs over the srcs.tcl of a synth record" 1 "$RUN" srcs "$D"
t "F21 seeded: <dir> inside the tree"           1 "$RUN" rtlsim "$Q/fpga/run1" $(img)
rm -rf "$Q/fpga/run1"
# production layout: synth in s, its three files copied to i (impl); those and i's route.dcp + route.dcp.src copied to sim (GLS of the
# routed netlist), SAIF + .ok staged, power in p
P=$T/k3; mkdir -p "$P/i" "$P/sim" "$P/stage"
t "F21 good: prod synth in s"                    0 "$RUN" synth "$P/s" xcstub 10
cp "$P/s/synth.dcp" "$P/s/synth.dcp.src" "$P/s/srcs.tcl" "$P/i/"
t "F21 good: prod impl in i (copied synth files)" 0 "$RUN" impl "$P/i" 10
cp "$P/s/synth.dcp" "$P/s/synth.dcp.src" "$P/s/srcs.tcl" "$P/i/route.dcp" "$P/i/route.dcp.src" "$P/sim/"      # F23: sim after impl
t "F21 good: prod sim with SAIF in sim (copied synth + route files)" 0 env QB_FPGA_SAIF="$P/sim/k3.saif" "$RUN" sim "$P/sim" $(img)
cp "$P/sim/k3.saif" "$P/sim/k3.saif.ok" "$P/stage/"
t "F21 good: prod power in p, dcp i/route.dcp, staged SAIF" 0 "$RUN" power "$P/p" "$P/i/route.dcp" 10 "$P/stage/k3.saif"
for x in s i sim p; do t "F21 good: prod check $x" 0 "$RUN" check "$P/$x"; done
# ---- F22 L3 / L4: the done verdict (prod layout s / i / sim / p from above)
vd() { "$RUN" verdict "$@" | tee -a "$T/vd.out" | grep -q '^QB_FPGA_VERDICT PASS part xcstub period 10 io 0.5$'; }
t "F22 L3 good: verdict PASS of the production layout" 0 vd "$P/s" "$P/i" "$P/sim" "$P/p"
cp -r "$P/i" "$P/i2"; env STUB_ROUTE=2 "$RUN" impl "$P/i2" 10 > /dev/null
t "F22 L3 seeded: power of an older route (re-impl in i2)" 1 vd "$P/s" "$P/i2" "$P/sim" "$P/p"
cp -r "$P/sim" "$P/sim2"; echo other > "$P/sim2/synth.dcp"
t "F22 L3 seeded: sim dir with another synth.dcp"        1 vd "$P/s" "$P/i" "$P/sim2" "$P/p"
cp -r "$P/sim" "$P/sim3"; sed -i 's/images 3 done 3\(.*\)distinct 3/images 2 done 2\1distinct 2/' "$P/sim3/k3.saif.ok"
t "F22 L3 seeded: SAIF record with a 2-image PASS line"  1 vd "$P/s" "$P/i" "$P/sim3" "$P/p"
cp -r "$P/i" "$P/i4"; "$RUN" impl "$P/i4" 12 > /dev/null; "$RUN" power "$P/p4" "$P/i4/route.dcp" 12 "$P/stage/k3.saif" > /dev/null
t "F22 L3 seeded: impl and power at 12 ns, synth at 10 ns"  1 vd "$P/s" "$P/i4" "$P/sim" "$P/p4"
"$RUN" power "$P/p5" "$P/i/route.dcp" 10 > /dev/null
t "F22 L3 seeded: vectorless power only"                 1 vd "$P/s" "$P/i" "$P/sim" "$P/p5"
cp -r "$P/p" "$P/p6"; sed -i 's/confidence=High/confidence=Medium/' "$P/p6/power.log"
t "F22 L3 seeded: power.log edited to confidence Medium" 1 vd "$P/s" "$P/i" "$P/sim" "$P/p6"
cp -r "$P/i" "$P/i7"; sed -i 's/^QB_FPGA_WNS route 0.1/QB_FPGA_WNS route -1/' "$P/i7/impl.log"
t "F22 L3 seeded: impl.log with a failing route WNS"     1 vd "$P/s" "$P/i7" "$P/sim" "$P/p"
cp -r "$P/i" "$P/i8"; rm "$P/i8/route.dcp.src"
t "F22 L3 seeded: no route.dcp.src"                      1 vd "$P/s" "$P/i8" "$P/sim" "$P/p"
cp -r "$P/p" "$P/p9"; echo tampered >> "$P/p9/rpt/power_x.rpt"
t "F22 L4 seeded: a power_* report other than the main out file edited: check" 1 "$RUN" check "$P/p9"
t "F22 L3 seeded: same, verdict"                         1 vd "$P/s" "$P/i" "$P/sim" "$P/p9"
t "F22 L3 good: verdict PASS again"                      0 vd "$P/s" "$P/i" "$P/sim" "$P/p"

# ---- F23: done needs the GLS + SAIF of the netlist of the impl dir's route.dcp (prod layout s / i / sim / p from above)
D=$T/f23a; mkdir -p "$D"; cp "$P/s/synth.dcp" "$P/s/synth.dcp.src" "$P/s/srcs.tcl" "$D/"
t "F23 seeded: sim in a dir without route.dcp (synth only)"  1 "$RUN" sim "$D" $(img)
cp "$P/i/route.dcp" "$D/"
t "F23 seeded: sim, route.dcp without route.dcp.src"         1 "$RUN" sim "$D" $(img)
t "F23 good: records of the prod layout name route.dcp"      0 bash -c "grep -q '^in route.dcp' '$P/sim/qb_chip_funcsim.v.src' '$P/sim/k3.saif.ok' '$P/p/power.src' && grep -q '^in qb_chip_funcsim.v' '$P/sim/k3.saif.ok' && ! grep -q '^in synth.dcp' '$P/sim/qb_chip_funcsim.v.src' '$P/sim/k3.saif.ok'"
cp -r "$P/sim" "$P/sim_syn"; sed -i 's/^in route.dcp /in synth.dcp /' "$P/sim_syn/k3.saif.ok"
t "F23 seeded: verdict, SAIF record of a synth netlist (in synth.dcp)" 1 vd "$P/s" "$P/i" "$P/sim_syn" "$P/p"
m1=$(md5sum < "$P/i/route.dcp" | cut -c1-32)
# a second route (i2, STUB_ROUTE=2): its own sim dir (copied route files), SAIF and power
cp -r "$P/sim" "$P/sim_r2"; cp "$P/i2/route.dcp" "$P/i2/route.dcp.src" "$P/sim_r2/"
t "F23 good: sim with SAIF on the second route (copied)"      0 env QB_FPGA_SAIF="$P/sim_r2/r2.saif" "$RUN" sim "$P/sim_r2" $(img)
t "F23 sim of the second route deleted the SAIF record of the first" 0 absent "$P/sim_r2/k3.saif" "$P/sim_r2/k3.saif.ok"
mkdir -p "$P/stage_r2"; cp "$P/sim_r2/r2.saif" "$P/sim_r2/r2.saif.ok" "$P/stage_r2/"
t "F23 seeded: power with the SAIF of another route.dcp"      1 "$RUN" power "$P/p_x" "$P/i2/route.dcp" 10 "$P/stage/k3.saif"
t "F23 good: power of the second route with its SAIF"         0 "$RUN" power "$P/p_r2" "$P/i2/route.dcp" 10 "$P/stage_r2/r2.saif"
t "F23 good: verdict PASS of the second route (s / i2 / sim_r2 / p_r2)" 0 vd "$P/s" "$P/i2" "$P/sim_r2" "$P/p_r2"
t "F23 seeded: verdict, sim dir of the first route, impl dir of the second" 1 vd "$P/s" "$P/i2" "$P/sim" "$P/p_r2"
t "F23 seeded: verdict, sim dir of the second route, impl dir of the first" 1 vd "$P/s" "$P/i" "$P/sim_r2" "$P/p"
cp -r "$P/sim_r2" "$P/sim_r2b"; sed -i "s/^in route.dcp .*/in route.dcp $m1/" "$P/sim_r2b/r2.saif.ok"
t "F23 seeded: verdict, SAIF record names the other route.dcp" 1 vd "$P/s" "$P/i2" "$P/sim_r2b" "$P/p_r2"
t "F23 good: verdict PASS of the first route again"           0 vd "$P/s" "$P/i" "$P/sim" "$P/p"

# ---- F23 L1: relative <dcp> / <saif> (vivado_run cds into the dir)
t "F23 L1 good: power with relative dcp and saif"             0 bash -c "cd '$P' && '$RUN' power p_rel i/route.dcp 10 stage/k3.saif"
t "F23 L1 good: its verdict PASS"                             0 vd "$P/s" "$P/i" "$P/sim" "$P/p_rel"
cp -r "$P/sim" "$P/sim_rel"
t "F23 L1 good: sim with a relative SAIF path"                0 bash -c "cd '$P' && QB_FPGA_SAIF=sim_rel/rel.saif '$RUN' sim sim_rel $(img)"

# ---- F23 L2: stale SAIF records of a dir are deleted by the steps that invalidate them; two records of one SAIF are refused
D=$T/f23l2
t "F23 L2 good: synth, impl, sim with a SAIF in the dir"      0 bash -c "'$RUN' synth '$D' xcstub 10 && '$RUN' impl '$D' 10 && QB_FPGA_SAIF='$D/old.saif' '$RUN' sim '$D' $(img)"
t "F23 L2 good: check with the SAIF record"                   0 "$RUN" check "$D"
t "F23 L2 good: re-synth (another part), impl"                0 bash -c "'$RUN' synth '$D' xcother 10 && '$RUN' impl '$D' 10"
t "F23 L2 re-synth deleted the old SAIF and its record"       0 absent "$D/old.saif" "$D/old.saif.ok"
t "F23 L2 seeded: stale record after re-synth: check passes"  0 "$RUN" check "$D"
mkdir -p "$D/sub"
t "F23 L2 good: sim with a SAIF in a subdir"                  0 env QB_FPGA_SAIF="$D/sub/new.saif" "$RUN" sim "$D" $(img)
t "F23 L2 good: re-impl deletes it"                           0 bash -c "'$RUN' impl '$D' 10 && [ ! -e '$D/sub/new.saif.ok' ]"
cp -r "$P/sim" "$P/sim_dup"; cp "$P/sim/k3.saif" "$P/sim_dup/dup.saif"; cp "$P/sim/k3.saif.ok" "$P/sim_dup/dup.saif.ok"
t "F23 L2 good: check of the dir with the duplicate record"   0 "$RUN" check "$P/sim_dup"
t "F23 L2 seeded: verdict, two records of the SAIF of power.src (ambiguous)" 1 vd "$P/s" "$P/i" "$P/sim_dup" "$P/p"

# ---- F23 L3: periods are numbers
cp -r "$P/i" "$P/i10"
t "F23 L3 good: impl and power at 10.0 (synth 10)"            0 bash -c "'$RUN' impl '$P/i10' 10.0 && '$RUN' power '$P/p10' '$P/i10/route.dcp' 10.0 '$P/stage/k3.saif'"
t "F23 L3 good: verdict PASS with 10.0 vs 10"                 0 vd "$P/s" "$P/i10" "$P/sim" "$P/p10"
t "F23 L3 good: verdict PASS with 1e1 vs 10 (power)"          0 bash -c "'$RUN' power '$P/p10b' '$P/i10/route.dcp' 1e1 '$P/stage/k3.saif' && '$RUN' verdict '$P/s' '$P/i10' '$P/sim' '$P/p10b' | grep -q '^QB_FPGA_VERDICT PASS part xcstub period 10 io 0.5$'"
cp -r "$P/i" "$P/i11"
t "F23 L3 seeded: impl at 0"                                  1 "$RUN" impl "$P/i11" 0
t "F23 L3 seeded: impl at abc"                                1 "$RUN" impl "$P/i11" abc
t "F23 L3 seeded: impl at 12 (period differs): verdict"       1 bash -c "'$RUN' impl '$P/i11' 12 && '$RUN' power '$P/p11' '$P/i11/route.dcp' 12 '$P/stage/k3.saif' && '$RUN' verdict '$P/s' '$P/i11' '$P/sim' '$P/p11' | grep -q '^QB_FPGA_VERDICT PASS part xcstub period 10 io 0.5$'"

# ---- F23 L4: a SAIF input that is the output power.saif of the power dir
mkdir -p "$P/p_l4"; cp "$P/stage/k3.saif" "$P/p_l4/power.saif"; cp "$P/stage/k3.saif.ok" "$P/p_l4/power.saif.ok"
t "F23 L4 seeded: power with the SAIF input <power dir>/power.saif" 1 "$RUN" power "$P/p_l4" "$P/i/route.dcp" 10 "$P/p_l4/power.saif"
t "F23 L4 the refused power left its input"                   0 present "$P/p_l4/power.saif" "$P/p_l4/power.saif.ok"
t "F23 L4 good: power, SAIF input named otherwise, same dir"  0 bash -c "cp '$P/stage/k3.saif' '$P/stage/k3.saif.ok' '$P/p_l4/' && '$RUN' power '$P/p_l4' '$P/i/route.dcp' 10 '$P/p_l4/k3.saif'"

# ---- F23 L5: the SAIF record anywhere under the sim dir
cp -r "$P/sim" "$P/sim_deep"; mkdir -p "$P/sim_deep/saifs/a"; mv "$P/sim_deep/k3.saif" "$P/sim_deep/k3.saif.ok" "$P/sim_deep/saifs/a/"
t "F23 L5 good: verdict, record in a subdir of the sim dir"   0 vd "$P/s" "$P/i" "$P/sim_deep" "$P/p"
cp -r "$P/sim_deep" "$P/sim_deep2"; echo x >> "$P/sim_deep2/saifs/a/k3.saif"
t "F23 L5 seeded: verdict, SAIF of the subdir record edited"  1 vd "$P/s" "$P/i" "$P/sim_deep2" "$P/p"
rm -rf "$P/sim_deep3"; cp -r "$P/sim_deep" "$P/sim_deep3"; rm -r "$P/sim_deep3/saifs"
t "F23 L5 seeded: verdict, no SAIF record under the sim dir"  1 vd "$P/s" "$P/i" "$P/sim_deep3" "$P/p"


echo other > "$P/i/synth.dcp"
t "F21 seeded: another synth.dcp next to the original record: impl" 1 "$RUN" impl "$P/i" 10
# ---- F22 B2: QB_FPGA_IO is in the key of the synth and impl records
D=$T/io1
t "F22 B2 good: synth at io 0.4"                  0 env QB_FPGA_IO=0.4 "$RUN" synth "$D" xcstub 10
t "F22 B2 seeded: impl at the default io 0.5"     1 "$RUN" impl "$D" 10
t "F22 B2 good: impl at io 0.4"                   0 env QB_FPGA_IO=0.4 "$RUN" impl "$D" 10
t "F22 B2 good: sim (record independent of io)"   0 "$RUN" sim "$D" $(img)
t "F22 B2 good: power"                            0 "$RUN" power "$D" "$D/route.dcp" 10
t "F22 B2 good: check"                            0 "$RUN" check "$D"
sed -i 's/^io 0.4$/io 0.5/' "$D/synth.dcp.src"
t "F22 B2 seeded: synth.dcp.src claims io 0.5: sim" 1 "$RUN" sim "$D" $(img)
t "F22 B2 seeded: synth.dcp.src claims io 0.5: impl at 0.5" 1 "$RUN" impl "$D" 10

# ---- F22 L6: files that are not sources do not invalidate the records; other tree files do
D=$T/l6
t "F22 L6 good: synth"                            0 "$RUN" synth "$D" xcstub 10
mkdir -p "$Q/fpga/__pycache__" "$Q/hw/tb/__pycache__"; touch "$Q/fpga/__pycache__/a.pyc" "$Q/hw/tb/__pycache__/b.cpython-311.pyc" "$Q/hw/tb/x.pyc" "$Q/fpga/.run.sh.swp" "$Q/fpga/clk.xdc~"
t "F22 L6 good: __pycache__, *.pyc, *.swp, *~ added: check" 0 "$RUN" check "$D"
rm -rf "$Q/fpga/__pycache__" "$Q/hw/tb/__pycache__" "$Q/hw/tb/x.pyc" "$Q/fpga/.run.sh.swp" "$Q/fpga/clk.xdc~"
echo x > "$Q/fpga/extra.txt"
t "F22 L6 seeded: another file added under fpga: check" 1 "$RUN" check "$D"
rm "$Q/fpga/extra.txt"
t "F22 L6 good: check, tree as at synth"          0 "$RUN" check "$D"

D=$T/k2
t "F21 good: synth"                           0 "$RUN" synth "$D" xcstub 10
t "F21 good: rtlsim"                            0 "$RUN" rtlsim "$D" $(img)
echo '// deployed commit B' >> "$Q/hw/rtl/qb_chip.sv"
t "F21 seeded: rtlsim, source changed after synth" 1 "$RUN" rtlsim "$D" $(img)
t "F21 refused rtlsim leaves no PASS log / logits" 0 absent "$D/rtlsim/sim_chip_fpga_rtl.log" "$D/rtlsim/logits_img0_fpga_rtl.txt"
cp "$T/qb_chip.sv.good" "$Q/hw/rtl/qb_chip.sv"

# ---- F27: the netlist step refuses a (null)-named scope (QB_FPGA_FAIL with the count and the first name), before any GLS
D=$T/f27
t "F27 good: synth"                           0 "$RUN" synth "$D" xcstub 10
t "F27 good: impl"                            0 "$RUN" impl "$D" 10
t "F27 seeded: sim, netlist with (null) names" 1 env STUB_NULL=1 "$RUN" sim "$D" $(img)
t "F27 seeded: the refusal names the count and the first name" 0 bash -c "STUB_NULL=1 '$RUN' sim '$D' $(img) | grep -qF 'QB_FPGA_FAIL: $D/qb_chip_funcsim.v: 2 lines with (null)-named entries (unnamed RTL scopes), first \\(null)[0].b_nx[9].nx'"
t "F27 good: sim, netlist without (null) names" 0 "$RUN" sim "$D" $(img)

# ---- F28 B1 / L4: QB_FPGA_IO is a number 0 < io <= 1, normalised (.5 is 0.5)
D=$T/f28io
for x in 10 0 -0.5 1.5 abc 0x1; do t "F28 B1 seeded: synth at QB_FPGA_IO='$x'" 1 env QB_FPGA_IO="$x" "$RUN" synth "$D" xcstub 10; done
t "F28 B1 seeded: a refused io leaves no synth.dcp"  0 absent "$D/synth.dcp" "$D/synth.dcp.src"
t "F28 B1 good: synth at io 1"                       0 env QB_FPGA_IO=1 "$RUN" synth "$D" xcstub 10
t "F28 L4 good: synth at io .5"                      0 env QB_FPGA_IO=.5 "$RUN" synth "$D" xcstub 10
t "F28 L4 good: impl at io 0.50 (.5 is 0.5)"         0 env QB_FPGA_IO=0.50 "$RUN" impl "$D" 10
t "F28 L4 good: the record holds io 0.5"             0 grep -qx 'io 0.5' "$D/synth.dcp.src"
t "F28 B1 seeded: impl at QB_FPGA_IO=10"             1 env QB_FPGA_IO=10 "$RUN" impl "$D" 10
t "F28 B1 seeded: verdict at QB_FPGA_IO=10"          1 env QB_FPGA_IO=10 "$RUN" verdict "$D" "$D" "$D" "$D"

# ---- F28 L3: the netlist check matches (null) anywhere in a name, like saif_prep
D=$T/f28nn
t "F28 L3 good: synth"                                    0 "$RUN" synth "$D" xcstub 10
t "F28 L3 good: impl"                                     0 "$RUN" impl "$D" 10
t "F28 L3 seeded: sim, (null) inside an escaped name"     1 env STUB_NULL=1 STUB_NULL_PRE='\g_wbc.' "$RUN" sim "$D" $(img)
t "F28 L3 good: sim, no (null)"                           0 "$RUN" sim "$D" $(img)

# ---- DES: a second design selected by QB_FPGA_DESIGN, built from stub files in $T/qf: chip qf_chip (file list importing
# qc18bacc's qb_dec.sv, bench tb_qf_chip, RTL-sim script run_tb_qf_chip.sh, tag QF_CHIP_TB) and the sub-block qf_pe (no bench)
X=$T/qf; mkdir -p "$X/fpga" "$X/hw/rtl" "$X/hw/tb" "$T/qbad"
printf '%s\n' '// stub chip' '+define+QF_STUB=1' 'qf_pe.sv' 'qf_chip.sv' '../../../tree/qc18bacc/hw/rtl/qb_dec.sv' > "$X/hw/rtl/qf_chip.f"
echo 'qf_pe.sv' > "$X/hw/rtl/qf_pe.f"
for m in qf_pe qf_chip; do echo "module $m (input clk, input rst_n); endmodule" > "$X/hw/rtl/$m.sv"; done
echo 'module tb_qf_chip; endmodule' > "$X/hw/tb/tb_qf_chip.sv"
cat > "$X/hw/tb/run_tb_qf_chip.sh" << 'EOF'
#!/usr/bin/env bash
# stub RTL-sim script of the contract: checks its inputs, prints the bench's line (STUB_QF), writes the logits
p=$1; shift; n=$#
case " $QB_FPGA_SRCS " in *"/qf/hw/rtl/qf_chip.sv "*) ;; *) echo "no qf_chip.sv in QB_FPGA_SRCS"; exit 1 ;; esac
case " $QB_FPGA_DEFS " in *" QF_FPGA=1 "*) ;; *) echo "no QF_FPGA=1 in QB_FPGA_DEFS"; exit 1 ;; esac
[ -d "$p" ] && [ -f "$QB_FPGA_TB" ] && [ "$QB_FPGA_TB_TOP" = tb_qf_chip ] && [ -d "$QB_FPGA_OUT" ] && [ "$QB_FPGA_TAG" = _fpga_rtl ] || exit 1
case ${STUB_QF:-pass} in
pass) echo "QF_CHIP_TB images $n done $n err 0 distinct $n PASS" ;;
tag)  echo "QB_CHIP_TB images $n done $n err 0 distinct $n PASS" ;;
fail) echo "QF_CHIP_TB images $n done $n err 1 distinct $n FAIL" ;;
dist) echo "QF_CHIP_TB images $n done $n err 0 distinct $((n - 1)) PASS" ;;
rc1)  echo "QF_CHIP_TB images $n done $n err 0 distinct $n PASS"; exit 1 ;;
esac
for ((i = 0; i < n; i++)); do echo 1 > "$QB_FPGA_OUT/logits_img$i$QB_FPGA_TAG.txt"; done
EOF
chmod +x "$X/hw/tb/run_tb_qf_chip.sh"
QC=$X/fpga/qf_chip.design; QP=$X/fpga/qf_pe.design
printf '%s\n' '# stub chip' 'top qf_chip' 'flist ../hw/rtl/qf_chip.f' 'defines +define+QF_FPGA=1' 'tb ../hw/tb/tb_qf_chip.sv' 'tb_top tb_qf_chip' \
    'rtlsim ../hw/tb/run_tb_qf_chip.sh' 'tag QF_CHIP_TB' 'saif tb_qf_chip/dut' 'name qf_chip' 'root ../hw/rtl' 'root ../hw/tb' 'root ../fpga' > "$QC"
printf '%s\n' 'top qf_pe' 'flist ../hw/rtl/qf_pe.f' 'root ../hw/rtl' 'root ../fpga' > "$QP"
qf() { QB_FPGA_DESIGN=$QC "$@"; }        # <command> under the chip design
qp() { QB_FPGA_DESIGN=$QP "$@"; }        # under the sub-block design
qvd() { QB_FPGA_DESIGN=$QC "$RUN" verdict "$@" | tee -a "$T/vd.out" | grep -q "^QB_FPGA_VERDICT PASS part xcstub period 10 io 0.5 design $QC\$"; }
D=$T/qa; S=$T/qa/qa.saif
t "DES good: synth of qf_chip"                       0 qf "$RUN" synth "$D" xcstub 10
t "DES good: synth read top qf_chip"                 0 grep -qx 'synth xcstub qf_chip' "$D/synth.dcp"
t "DES good: srcs.tcl = its file list + defines, no qb_chip defines" 0 bash -c "grep -q '/qf/hw/rtl/qf_chip.sv' '$D/srcs.tcl' && grep -q '/hw/rtl/qb_dec.sv' '$D/srcs.tcl' && grep -qx 'set QB_DEFS { QF_STUB=1 QF_FPGA=1}' '$D/srcs.tcl'"
t "DES good: impl"                                   0 qf "$RUN" impl "$D" 10
t "DES good: rtlsim 3 images (its script, its PASS line)" 0 qf "$RUN" rtlsim "$D" $(img)
t "DES good: rtlsim log and logits in <dir>/rtlsim"  0 present "$D/rtlsim/sim_chip_fpga_rtl.log" "$D/rtlsim/logits_img2_fpga_rtl.txt"
t "DES good: sim with SAIF"                          0 env QB_FPGA_SAIF="$S" QB_FPGA_DESIGN="$QC" "$RUN" sim "$D" $(img)
t "DES good: netlist and record named qf_chip"       0 present "$D/qf_chip_funcsim.v" "$D/qf_chip_funcsim.v.src"
t "DES good: SAIF power (strip tb_qf_chip/dut)"      0 qf "$RUN" power "$D" "$D/route.dcp" 10 "$S"
t "DES good: check"                                  0 qf "$RUN" check "$D"
t "DES good: verdict PASS, naming the description"   0 qvd "$D" "$D" "$D" "$D"
# the RTL and gate-level PASS lines: tag, count, distinct, exit status (seeded on a copy)
cp -r "$D" "$T/qb"; E=$T/qb
t "DES seeded: rtlsim, PASS line of another tag (QB_CHIP_TB)" 1 env STUB_QF=tag QB_FPGA_DESIGN="$QC" "$RUN" rtlsim "$E" $(img)
t "DES seeded: rtlsim, FAIL line"                    1 env STUB_QF=fail QB_FPGA_DESIGN="$QC" "$RUN" rtlsim "$E" $(img)
t "DES seeded: rtlsim, distinct 2 of 3"              1 env STUB_QF=dist QB_FPGA_DESIGN="$QC" "$RUN" rtlsim "$E" $(img)
t "DES seeded: rtlsim, PASS line with exit status 1" 1 env STUB_QF=rc1 QB_FPGA_DESIGN="$QC" "$RUN" rtlsim "$E" $(img)
t "DES seeded: sim, GLS line of another tag"         1 env STUB_TAG=QB_CHIP_TB QB_FPGA_DESIGN="$QC" "$RUN" sim "$E" $(img)
t "DES seeded: sim, GLS line without the distinct token" 1 env STUB_VCS_OLD=1 QB_FPGA_DESIGN="$QC" "$RUN" sim "$E" $(img)
t "DES seeded: sim with SAIF, distinct 2 of 3"       1 env STUB_DIST=2 QB_FPGA_SAIF="$E/x.saif" QB_FPGA_DESIGN="$QC" "$RUN" sim "$E" $(img)
t "DES seeded: sim with SAIF, 2 images"              1 env QB_FPGA_SAIF="$E/x.saif" QB_FPGA_DESIGN="$QC" "$RUN" sim "$E" "$V/prog" "$V/img0" "$V/img1"
t "DES seeded: the refused SAIF runs left no SAIF"   0 absent "$E/x.saif" "$E/x.saif.ok"
cp -r "$D" "$T/qa3"; sed -i 's/images 3 done 3\(.*\)distinct 3/images 2 done 2\1distinct 2/' "$T/qa3/qa.saif.ok"
t "DES seeded: verdict, SAIF record with a 2-image PASS line" 1 qvd "$D" "$D" "$T/qa3" "$D"
# another route of the same synth.dcp: its route, netlist and SAIF are not those of the first
cp -r "$D" "$T/qr2"; t "DES good: re-impl, a second route" 0 env STUB_ROUTE=2 QB_FPGA_DESIGN="$QC" "$RUN" impl "$T/qr2" 10
t "DES seeded: verdict, impl dir of the second route"  1 qvd "$D" "$T/qr2" "$D" "$D"
t "DES seeded: power, the SAIF of the first route on the second" 1 qf "$RUN" power "$T/qpx" "$T/qr2/route.dcp" 10 "$S"
cp -r "$D" "$T/qn2"; cp "$T/qr2/route.dcp" "$T/qr2/route.dcp.src" "$T/qn2/"
t "DES seeded: verdict, sim dir with the netlist and SAIF of the first route" 1 qvd "$D" "$T/qr2" "$T/qn2" "$D"
# records of the other design, and of a sub-block, are refused
t "DES seeded: qf_chip records under qb_chip: check"   1 "$RUN" check "$D"
t "DES seeded: qf_chip records under qb_chip: verdict" 1 vd "$D" "$D" "$D" "$D"
cp -r "$D" "$T/qc1"; t "DES seeded: qf_chip synth.dcp under qb_chip: impl" 1 "$RUN" impl "$T/qc1" 10
t "DES seeded: qb_chip records under qf_chip: check"   1 qf "$RUN" check "$P/s"
t "DES seeded: qb_chip records under qf_chip: verdict" 1 qvd "$P/s" "$P/i10" "$P/sim" "$P/p10"
t "DES good: qb_chip verdict unchanged"                0 vd "$P/s" "$P/i10" "$P/sim" "$P/p10"
mkdir -p "$T/qc2"; cp "$P/s/synth.dcp" "$P/s/synth.dcp.src" "$P/s/srcs.tcl" "$T/qc2/"
t "DES seeded: qb_chip synth.dcp under qf_chip: impl"  1 qf "$RUN" impl "$T/qc2" 10
# sub-block qf_pe: synth + impl with the same gate; the chip-level steps are refused
F=$T/qpe
t "DES good: synth of the sub-block qf_pe"           0 qp "$RUN" synth "$F" xcstub 10
t "DES good: synth read top qf_pe"                   0 grep -qx 'synth xcstub qf_pe' "$F/synth.dcp"
t "DES seeded: qf_pe impl, WPWS -0.1"                1 env STUB_WPWS=-0.1 QB_FPGA_DESIGN="$QP" "$RUN" impl "$F" 10
t "DES seeded: qf_pe impl, check_timing loops 3"     1 env STUB_CT="loops 3" QB_FPGA_DESIGN="$QP" "$RUN" impl "$F" 10
t "DES good: qf_pe impl"                             0 qp "$RUN" impl "$F" 10
t "DES good: qf_pe check"                            0 qp "$RUN" check "$F"
t "DES seeded: qf_pe rtlsim (no bench)"              1 qp "$RUN" rtlsim "$F" $(img)
t "DES seeded: qf_pe sim (no bench)"                 1 qp "$RUN" sim "$F" $(img)
t "DES seeded: qf_pe power (no bench)"               1 qp "$RUN" power "$F" "$F/route.dcp" 10
t "DES seeded: qf_pe verdict (no bench)"             1 bash -c "QB_FPGA_DESIGN='$QP' '$RUN' verdict '$F' '$F' '$F' '$F' | grep -q '^QB_FPGA_VERDICT PASS'"
cp -r "$F" "$T/qpe2"; t "DES seeded: qf_pe synth.dcp under qf_chip: impl" 1 qf "$RUN" impl "$T/qpe2" 10
t "DES seeded: qf_chip records under qf_pe: check"   1 qp "$RUN" check "$D"
# a file of the second design changed after synth: its RTL, an imported qc18bacc source, its bench script, another file under a root,
# the description
for f in "$X/hw/rtl/qf_chip.sv" "$X/hw/rtl/qf_pe.sv" "$Q/hw/rtl/qb_dec.sv" "$X/hw/tb/run_tb_qf_chip.sh" "$X/hw/tb/notes.txt" "$QC"; do
    [ -f "$f" ] && cp "$f" "$T/keep" || rm -f "$T/keep"; echo '# changed' >> "$f"
    t "DES seeded: ${f#$T/} changed after synth: check"  1 qf "$RUN" check "$D"
    t "DES seeded: ${f#$T/} changed after synth: impl"   1 qf "$RUN" impl "$T/qb" 10
    if [ -f "$T/keep" ]; then cp "$T/keep" "$f"; else rm "$f"; fi
    t "DES good: ${f#$T/} restored: check"               0 qf "$RUN" check "$D"
done
t "DES good: verdict PASS again"                     0 qvd "$D" "$D" "$D" "$D"
# the description: top and file list required, known keys only, existing paths, bench fields all or none
for x in 'top' 'flist' 'tag' 'unknown' 'flist2' 'twice' 'spaced'; do
    case $x in
    top|flist|tag) grep -v "^$x " "$QC" ;;
    unknown) cat "$QC"; echo 'clock clk' ;;
    flist2)  sed 's#^flist .*#flist ../hw/rtl/none.f#' "$QC" ;;
    twice)   cat "$QC"; echo 'top qf_pe' ;;
    spaced)  sed 's#^top .*#top qf_chip qf_pe#' "$QC" ;;
    esac | sed "s#\.\./#$X/#" > "$T/qbad/$x.design"
    t "DES seeded: description $x: synth"  1 env QB_FPGA_DESIGN="$T/qbad/$x.design" "$RUN" synth "$T/qbad/run" xcstub 10
done
t "DES good: the same description outside the package (absolute paths): synth" 0 bash -c "sed 's#\.\./#$X/#' '$QC' > '$T/qbad/ok.design' && QB_FPGA_DESIGN='$T/qbad/ok.design' '$RUN' synth '$T/qbad/run' xcstub 10"
t "DES seeded: QB_FPGA_DESIGN of a missing file"     1 env QB_FPGA_DESIGN="$T/qbad/none.design" "$RUN" synth "$T/qbad/run" xcstub 10
t "DES seeded: <dir> inside a root of the design"    1 qf "$RUN" synth "$X/hw/rtl/run1" xcstub 10
t "DES the refused <dir> was not created"            0 absent "$X/hw/rtl/run1"

# ---- BLK: blocksim, the block bench of a sub-block on its routed netlist: the real fp16acc/fpga/qf_pe.design, bench file list,
# run script fp16acc/hw/tb/run_tb.sh and generator gen.py (with qc18bacc/compile/pe_code.py), stub vcs / simv (bench tb_qf_pe)
mkdir -p "$Q/compile" && cp -r "$ROOT/../fp16acc" "$T/tree/" && cp "$ROOT/__init__.py" "$Q/" && cp "$ROOT/compile/__init__.py" "$ROOT/compile/pe_code.py" "$Q/compile/"
QE=$T/tree/fp16acc/fpga/qf_pe.design; G=$T/blk
qe() { QB_FPGA_DESIGN=$QE "$@"; }        # <command> under the qf_pe description with its block bench
t "BLK seeded: blocksim before impl (no route.dcp)"    1 qe "$RUN" blocksim "$G" 500 1
t "BLK good: synth of qf_pe"                           0 qe "$RUN" synth "$G" xcstub 10
t "BLK good: impl"                                     0 qe "$RUN" impl "$G" 10
t "BLK good: blocksim"                                 0 qe "$RUN" blocksim "$G" 500 1
t "BLK good: netlist, its log and record"              0 present "$G/qf_pe_funcsim.v.src" "$G/qf_pe_blocksim.log" "$G/qf_pe_blocksim.log.ok"
t "BLK good: the record: PASS line, in route.dcp and the netlist" 0 bash -c "head -1 '$G/qf_pe_blocksim.log.ok' | grep -q '^QF_PE_TB GLS vectors [0-9]* checks 64 err 0 PASS$' && grep -q \"^in route.dcp \$(md5sum < '$G/route.dcp' | cut -c1-32)\$\" '$G/qf_pe_blocksim.log.ok' && grep -q \"^in qf_pe_funcsim.v \$(md5sum < '$G/qf_pe_funcsim.v' | cut -c1-32)\$\" '$G/qf_pe_blocksim.log.ok'"
t "BLK good: gen.py got the compiled bench's configuration" 0 grep -q '^QF_PE_GEN cycles [0-9]* lat 5 npe 2 kb 9 acc_w 52 n 500 seed 1 ' "$G/blocksim/vcs/run.log"
t "BLK good: two simulator runs (+cfg, vectors), exit status 0" 0 bash -c "[ \$(grep -c '^QB_FPGA_BENCH_EXIT 0$' '$G/qf_pe_blocksim.log') = 2 ]"
t "BLK good: check"                                    0 qe "$RUN" check "$G"
# the bench's line, the simulator's exit status, the run script's (each on a copy holding a PASS record: none may be left)
for m in rtl tag fail rc1 cfgrc; do
    rm -rf "$T/blk_$m"; cp -r "$G" "$T/blk_$m"
    t "BLK seeded: blocksim, bench STUB_PE=$m"          1 env STUB_PE=$m QB_FPGA_DESIGN="$QE" "$RUN" blocksim "$T/blk_$m" 500 1
    t "BLK seeded: STUB_PE=$m left no PASS log or record" 0 absent "$T/blk_$m/qf_pe_blocksim.log" "$T/blk_$m/qf_pe_blocksim.log.ok"
done
t "BLK seeded: blocksim, netlist mode with a configuration argument" 1 qe "$RUN" blocksim "$T/blk_rtl" 500 1 2
t "BLK seeded: blocksim, QB_FPGA_SIM=other"            1 env QB_FPGA_SIM=other QB_FPGA_DESIGN="$QE" "$RUN" blocksim "$T/blk_rtl" 500 1
# a run script that ignores the bench's exit status: the runner's record of the simulator's status refuses it
QL=$T/qlax/qf_pe_lax.design; mkdir -p "$T/qlax"
printf '%s\n' '#!/usr/bin/env bash' '# stub run script: the bench on a vector file, its exit status ignored' 'mkdir -p "$QB_FPGA_OUT" && echo 1 > "$QB_FPGA_OUT/v"' \
    '"$QB_FPGA_BENCH" +stim="$QB_FPGA_OUT/v" +exp="$QB_FPGA_OUT/v"; exit 0' > "$T/qlax/run_lax.sh"; chmod +x "$T/qlax/run_lax.sh"
sed "s#^block_run .*#block_run run_lax.sh#; s#\.\./#$T/tree/fp16acc/#" "$QE" > "$QL"
ql() { QB_FPGA_DESIGN=$QL "$@"; }
t "BLK good: lax run script: synth"                    0 ql "$RUN" synth "$T/blk_lax" xcstub 10
t "BLK good: lax run script: impl"                     0 ql "$RUN" impl "$T/blk_lax" 10
t "BLK good: lax run script: blocksim"                 0 ql "$RUN" blocksim "$T/blk_lax"
t "BLK seeded: lax run script, simulator exit status 1 with a PASS line" 1 env STUB_PE=rc1 QB_FPGA_DESIGN="$QL" "$RUN" blocksim "$T/blk_lax"
t "BLK seeded: the refused lax run left no PASS log"   0 absent "$T/blk_lax/qf_pe_blocksim.log" "$T/blk_lax/qf_pe_blocksim.log.ok"
# another route of the same synth.dcp: its netlist and record are not those of the first
rm -rf "$T/blk_r2"; cp -r "$G" "$T/blk_r2"
t "BLK good: a second route and its blocksim"          0 bash -c "STUB_ROUTE=2 QB_FPGA_DESIGN='$QE' '$RUN' impl '$T/blk_r2' 10 && QB_FPGA_DESIGN='$QE' '$RUN' blocksim '$T/blk_r2' 500 1"
rm -rf "$T/blk_x"; cp -r "$G" "$T/blk_x"; cp "$T/blk_r2/qf_pe_funcsim.v" "$T/blk_r2/qf_pe_funcsim.v.src" "$T/blk_x/"
t "BLK seeded: check, the netlist of the second route next to the first's record" 1 qe "$RUN" check "$T/blk_x"
t "BLK good: blocksim with the second route's netlist: makes the netlist of its own route" 0 qe "$RUN" blocksim "$T/blk_x" 500 1
t "BLK good: ... and simulates that one"               0 cmp "$G/qf_pe_funcsim.v" "$T/blk_x/qf_pe_funcsim.v"
cp "$G/qf_pe_blocksim.log" "$G/qf_pe_blocksim.log.ok" "$T/blk_r2/"
t "BLK seeded: check, the first route's blocksim record copied to the second route's dir" 1 qe "$RUN" check "$T/blk_r2"
# a file the step reads, changed after synth: the bench, its file list, the harness RTL, the run script, the generator, a dep
for f in tb_qf_pe.sv tb_qf_pe.f ../rtl/qf_fx.sv run_tb.sh gen.py ../../../qc18bacc/compile/pe_code.py; do
    f=$T/tree/fp16acc/hw/tb/$f; cp "$f" "$T/keep"; echo '// changed' >> "$f"
    t "BLK seeded: ${f#$T/} changed after synth: blocksim" 1 qe "$RUN" blocksim "$T/blk_rtl" 500 1
    t "BLK seeded: ${f#$T/} changed after synth: check"    1 qe "$RUN" check "$G"
    cp "$T/keep" "$f"
    t "BLK good: ${f#$T/} restored: check"                 0 qe "$RUN" check "$G"
done
# the step needs a block bench: the 1-bit design (its records untouched by the refusal), a sub-block without one
rm -rf "$T/blk_q"; cp -r "$P/sim" "$T/blk_q"
t "BLK seeded: blocksim under the 1-bit design"        1 "$RUN" blocksim "$T/blk_q" 500 1
t "BLK good: the 1-bit dir still passes check"         0 "$RUN" check "$T/blk_q"
t "BLK seeded: blocksim of a sub-block without block bench" 1 qp "$RUN" blocksim "$F" 500 1
t "BLK seeded: blocksim records under the qf_pe description without block bench: check" 1 qp "$RUN" check "$G"
# the description: the block keys all or none, dep must be a file
for x in block_tag block_run; do
    grep -v "^$x " "$QE" | sed "s#\.\./#$T/tree/fp16acc/#" > "$T/qbad/no_$x.design"
    t "BLK seeded: description without $x: synth"      1 env QB_FPGA_DESIGN="$T/qbad/no_$x.design" "$RUN" synth "$T/qbad/run" xcstub 10
done
{ sed "s#\.\./#$T/tree/fp16acc/#" "$QE"; echo "dep $T/tree/fp16acc/hw"; } > "$T/qbad/depdir.design"
t "BLK seeded: description with a directory as dep: synth" 1 env QB_FPGA_DESIGN="$T/qbad/depdir.design" "$RUN" synth "$T/qbad/run" xcstub 10

# ---- SIMV: QB_FPGA_SIMV (run options of simv, in front of the plusargs) and QB_FPGA_VCS (compile options), their sim.log record
# line; the stubs write the argument list of each vcs / simv call to STUB_VCS_ARGS / STUB_ARGS
SO=$T/simv_sim; SB=$T/simv_blk; SV='-fgp=num_threads:7 -x'
firstline() { [ "$(head -1 "$1")" = "$2" ]; }                       # first line of file $1 is exactly $2
prefixed() { diff <(sed "s/^/$3 /" "$1") "$2" > /dev/null; }       # file $2 = file $1 with options $3 in front of every line
plusargs() { [ -s "$1" ] && ! grep -qv '^+' "$1"; }               # every argument list of file $1 starts with a plusarg
t "SIMV good: synth + impl of the chip"          0 bash -c "'$RUN' synth '$SO' xcstub 10 && '$RUN' impl '$SO' 10"
t "SIMV good: sim, QB_FPGA_SIMV unset"           0 env STUB_ARGS="$T/sa_unset" STUB_VCS_ARGS="$T/va_unset" "$RUN" sim "$SO" $(img)
t "SIMV unset: simv got the plusargs only"       0 plusargs "$T/sa_unset"
t "SIMV unset: no QB_FPGA_SIM_OPTS line in sim.log" 0 bash -c "! grep -q QB_FPGA_SIM_OPTS '$SO/vcs/sim.log' && grep -q '^QB_FPGA_BENCH_EXIT 0$' '$SO/vcs/sim.log'"
t "SIMV unset: runner is the plain one"          0 grep -Fxq '{ ./simv "$@"; } 2>&1 | tee -a sim.log; rc=${PIPESTATUS[0]}' "$SO/vcs/bench"
t "SIMV good: sim, QB_FPGA_SIMV set"             0 env STUB_ARGS="$T/sa_set" QB_FPGA_SIMV="$SV" "$RUN" sim "$SO" $(img)
t "SIMV sim: simv got the options in front of the plusargs" 0 prefixed "$T/sa_unset" "$T/sa_set" "$SV"
t "SIMV sim: the first line of sim.log is the record" 0 firstline "$SO/vcs/sim.log" "QB_FPGA_SIM_OPTS compile '' run '$SV'"
t "SIMV good: sim, QB_FPGA_VCS set"              0 env STUB_VCS_ARGS="$T/va_set" QB_FPGA_VCS=-fgp "$RUN" sim "$SO" $(img)
t "SIMV vcs: the compile got the option (and not without it)" 0 bash -c "grep -q ' -fgp -o simv' '$T/va_set' && ! grep -q -e -fgp '$T/va_unset'"
t "SIMV vcs: the record names the compile option" 0 firstline "$SO/vcs/sim.log" "QB_FPGA_SIM_OPTS compile '-fgp' run ''"
t "SIMV seeded: sim, QB_FPGA_SIMV set, QB_FPGA_SIM=xsim: refused" 1 env QB_FPGA_SIM=xsim QB_FPGA_SIMV="$SV" "$RUN" sim "$SO" $(img)
t "SIMV the xsim refusal names QB_FPGA_SIMV"     0 bash -c "QB_FPGA_SIM=xsim QB_FPGA_SIMV='$SV' '$RUN' sim '$SO' $(img) 2>&1 | grep -q 'QB_FPGA_FAIL: QB_FPGA_SIMV'"
t "SIMV seeded: sim with a failing bench (other tag), QB_FPGA_SIMV set" 1 env STUB_TAG=OTHER_TB QB_FPGA_SIMV="$SV" "$RUN" sim "$SO" $(img)
t "SIMV seeded: sim with options + old bench, record line does not make a PASS" 1 env STUB_VCS_OLD=1 QB_FPGA_SIMV="$SV" QB_FPGA_VCS=-fgp "$RUN" sim "$SO" $(img)
t "SIMV good: synth + impl of qf_pe"             0 bash -c "QB_FPGA_DESIGN='$QE' '$RUN' synth '$SB' xcstub 10 && QB_FPGA_DESIGN='$QE' '$RUN' impl '$SB' 10"
t "SIMV good: blocksim, QB_FPGA_SIMV unset"      0 env STUB_ARGS="$T/ba_unset" QB_FPGA_DESIGN="$QE" "$RUN" blocksim "$SB" 500 1
t "SIMV unset: blocksim simv got the plusargs only" 0 plusargs "$T/ba_unset"
t "SIMV unset: no QB_FPGA_SIM_OPTS line in the blocksim log" 0 bash -c "! grep -q QB_FPGA_SIM_OPTS '$SB/qf_pe_blocksim.log'"
t "SIMV good: blocksim, QB_FPGA_SIMV set"        0 env STUB_ARGS="$T/ba_set" QB_FPGA_SIMV="$SV" QB_FPGA_DESIGN="$QE" "$RUN" blocksim "$SB" 500 1
t "SIMV blocksim: both simv runs got the options in front of the plusargs" 0 prefixed "$T/ba_unset" "$T/ba_set" "$SV"
t "SIMV blocksim: one record line per simulator run, before it" 0 bash -c "[ \$(grep -c '^QB_FPGA_SIM_OPTS compile .. run .$SV.\$' '$SB/qf_pe_blocksim.log') = 2 ] && [ \$(grep -c '^QB_FPGA_BENCH_EXIT 0\$' '$SB/qf_pe_blocksim.log') = 2 ]"
t "SIMV blocksim: the record keeps the PASS log"  0 present "$SB/qf_pe_blocksim.log.ok"
for m in fail rc1; do
    t "SIMV seeded: blocksim, STUB_PE=$m, QB_FPGA_SIMV set" 1 env STUB_PE=$m QB_FPGA_SIMV="$SV" QB_FPGA_DESIGN="$QE" "$RUN" blocksim "$SB" 500 1
    t "SIMV seeded: STUB_PE=$m left no PASS log"  0 absent "$SB/qf_pe_blocksim.log" "$SB/qf_pe_blocksim.log.ok"
done
t "SIMV seeded: blocksim, QB_FPGA_SIMV set, QB_FPGA_SIM=xsim: refused" 1 env QB_FPGA_SIM=xsim QB_FPGA_SIMV="$SV" QB_FPGA_DESIGN="$QE" "$RUN" blocksim "$SB" 500 1

# ---- VEC: sealed vectors (vec_export / vec_src / vec_ckpt): the stub chip of DES with a stub export vstub.export in the tree root
# (python, the package vstub = vec_src); vectors exports + seals, vecs / sim / check / verdict verify; refusals are QB_FPGA_FAIL lines
Y=$T/tree/vstub; mkdir -p "$Y"; : > "$Y/__init__.py"; echo 'def logits(i): return "1%d\n2%d\n" % (i, i)' > "$Y/gold.py"
cat > "$Y/export.py" << 'EOF'
"""stub vector export: CKPT OUT [--images I ...] -> OUT/prog/prog.txt (the checkpoint's text), OUT/img<I>/img.txt, logits.txt;
STUB_EXP: topfile (also OUT/x.txt), noprog (OUT/program, no prog), symlink (img<I>/link.txt), badname (img<I>/"a b.txt")"""
import os
import sys

from vstub.gold import logits

ck, out, rest = sys.argv[1], sys.argv[2], sys.argv[3:]
v = os.environ.get("STUB_EXP", "")
p = os.path.join(out, "program" if v == "noprog" else "prog")
os.makedirs(p)
open(os.path.join(p, "prog.txt"), "w").write(open(ck).read())
if v == "topfile":
    open(os.path.join(out, "x.txt"), "w").write("x\n")
for i in (rest[1:] if rest[:1] == ["--images"] else ["0", "1", "2"]):
    d = os.path.join(out, "img" + i)
    os.makedirs(d)
    open(os.path.join(d, "img.txt"), "w").write("a%s\n" % i)
    open(os.path.join(d, "logits.txt"), "w").write(logits(int(i)))
    if v == "symlink":
        os.symlink("img.txt", os.path.join(d, "link.txt"))
    if v == "badname":
        open(os.path.join(d, "a b.txt"), "w").write("x\n")
EOF
# a second vstub (other logits) that PYTHONPATH (and its sitecustomize, which imports it first) would put in front of the tree's
mkdir -p "$T/alt/vstub"; cp "$Y/export.py" "$T/alt/vstub/"; : > "$T/alt/vstub/__init__.py"; echo 'def logits(i): return "9%d\n" % i' > "$T/alt/vstub/gold.py"
printf 'import sys\nsys.path.insert(0, "%s")\nimport vstub.gold\n' "$T/alt" > "$T/alt/sitecustomize.py"
cp "$Y/gold.py" "$T/gold.py.good"; echo 'ckpt A' > "$T/ck.pt"; echo 'ckpt B' > "$T/ck2.pt"
QS=$T/qbad/qs_chip.design; W=$T/vw; VS=$T/vs
{ sed "s#\.\./#$X/#" "$QC"; printf '%s\n' 'vec_export vstub.export' 'vec_src vstub/*.py' "vec_ckpt $(sha256sum < "$T/ck.pt" | cut -c1-64)"; } > "$QS"
qs() { QB_FPGA_DESIGN=$QS "$@"; }        # <command> under the sealed design
qsvd() { QB_FPGA_DESIGN=$QS "$RUN" verdict "$@" > "$T/qsvd.out"; grep -q "^QB_FPGA_VERDICT PASS part xcstub period 10 io 0.5 design $QS\$" "$T/qsvd.out"; }
vimg() { echo "$1/prog" "$1/img0" "$1/img1" "$1/img2"; }
vref() { "$@" > "$T/vref.out" 2>&1 && return 0; ! grep -q QB_FPGA_FAIL "$T/vref.out"; }   # status 1 = refused with a QB_FPGA_FAIL line
sealsha() { sha256sum < "$1/vectors.seal" | cut -c1-64; }
t "VEC good: vectors, export + seal into a fresh dir"  0 qs "$RUN" vectors "$VS" "$T/ck.pt" --images 0 1 2
t "VEC good: a seal in prog and in each image dir"     0 present "$VS/prog/vectors.seal" "$VS/img0/vectors.seal" "$VS/img1/vectors.seal" "$VS/img2/vectors.seal"
t "VEC good: the seal lists the files, the checkpoint, the arguments" 0 bash -c "grep -q '^file [0-9a-f]\{64\} logits.txt\$' '$VS/img1/vectors.seal' && grep -qx 'ckpt $(sha256sum < "$T/ck.pt" | cut -c1-64)' '$VS/img1/vectors.seal' && grep -q '^args .*--images 0 1 2\$' '$VS/img1/vectors.seal'"
t "VEC good: vecs"                                     0 qs "$RUN" vecs $(vimg "$VS")
t "VEC good: vecs prints prog + 3 QB_FPGA_VECTORS lines" 0 bash -c "[ \$(QB_FPGA_DESIGN='$QS' '$RUN' vecs $(vimg "$VS") | grep -c '^QB_FPGA_VECTORS ') = 4 ]"
t "VEC good: vectors with PYTHONPATH / PYTHONSAFEPATH of another vstub" 0 qs env PYTHONSAFEPATH=1 PYTHONPATH="$T/alt" "$RUN" vectors "$T/vs6" "$T/ck.pt" --images 0 1 2
t "VEC seeded: PYTHONPATH of another vstub did not change the export" 0 diff -r -x vectors.seal "$VS" "$T/vs6"
for v in topfile noprog symlink badname; do
    t "VEC seeded: vectors, export with $v"            1 vref qs env STUB_EXP=$v "$RUN" vectors "$T/vx_$v" "$T/ck.pt"
done
{ cat "$QS"; echo 'vec_src nothere/*.py'; } > "$T/qbad/vecnone.design"
t "VEC seeded: a vec_src pattern that matches nothing: vecs" 1 vref env QB_FPGA_DESIGN="$T/qbad/vecnone.design" "$RUN" vecs $(vimg "$VS")
cp -r "$VS" "$T/vs8"; sed -i 's/^export .*/export vstub.other/' "$T/vs8/img0/vectors.seal"
t "VEC seeded: a seal whose export is not vec_export: vecs" 1 vref qs "$RUN" vecs $(vimg "$T/vs8")
t "VEC good: synth + impl"                             0 bash -c "QB_FPGA_DESIGN='$QS' '$RUN' synth '$W' xcstub 10 && QB_FPGA_DESIGN='$QS' '$RUN' impl '$W' 10"
t "VEC good: sim with SAIF on sealed vectors"          0 qs env QB_FPGA_SAIF="$W/g.saif" "$RUN" sim "$W" $(vimg "$VS")
t "VEC good: the SAIF record has the 4 vector lines with their seals" 0 bash -c "[ \$(grep -c '^vec ' '$W/g.saif.ok') = 4 ] && grep -qx 'vec img2 $(sealsha "$VS/img2") $VS/img2' '$W/g.saif.ok' && head -1 '$W/g.saif.ok' | grep -q '^QF_CHIP_TB GLS images 3 done 3'"
t "VEC good: SAIF power"                               0 qs "$RUN" power "$W" "$W/route.dcp" 10 "$W/g.saif"
t "VEC good: check"                                    0 qs "$RUN" check "$W"
t "VEC good: verdict PASS"                             0 qsvd "$W" "$W" "$W" "$W"
t "VEC good: verdict printed the 4 QB_FPGA_VECTORS lines before its verdict line" 0 bash -c "[ \$(grep -c '^QB_FPGA_VECTORS ' '$T/qsvd.out') = 4 ] && tail -1 '$T/qsvd.out' | grep -q '^QB_FPGA_VERDICT PASS'"
cp -r "$W" "$T/vw0"
t "VEC good: sim without SAIF, QB_FPGA_SIMV and QB_FPGA_VCS set (no sign-off run)" 0 qs env QB_FPGA_SIMV=-x QB_FPGA_VCS=-y "$RUN" sim "$T/vw0" $(vimg "$VS")
cp -r "$VS" "$T/vs1"; sed -i '1s/^1/7/' "$T/vs1/img1/logits.txt"
t "VEC seeded: a logits byte changed after sealing: vecs"   1 vref qs "$RUN" vecs $(vimg "$T/vs1")
t "VEC seeded: same, sim"                              1 vref qs env STUB_ARGS="$T/vs1.args" STUB_VCS_ARGS="$T/vs1.vargs" "$RUN" sim "$T/vw0" $(vimg "$T/vs1")
t "VEC seeded: the refused sim compiled and ran nothing" 0 absent "$T/vs1.args" "$T/vs1.vargs"
cp -r "$VS" "$T/vs2"; echo x > "$T/vs2/img0/extra.txt"
t "VEC seeded: an extra file in a vector dir: vecs"    1 vref qs "$RUN" vecs $(vimg "$T/vs2")
t "VEC seeded: same, sim with SAIF"                    1 vref qs env QB_FPGA_SAIF="$T/vw0/g.saif" "$RUN" sim "$T/vw0" $(vimg "$T/vs2")
cp -r "$VS" "$T/vs3"; rm "$T/vs3/img2/vectors.seal"
t "VEC seeded: a vector dir without its seal: vecs"    1 vref qs "$RUN" vecs $(vimg "$T/vs3")
t "VEC seeded: same, sim"                              1 vref qs "$RUN" sim "$T/vw0" $(vimg "$T/vs3")
t "VEC seeded: vectors of another checkpoint (the step fails at its own check)" 1 vref qs "$RUN" vectors "$T/vs4" "$T/ck2.pt"
t "VEC seeded: same, vecs"                             1 vref qs "$RUN" vecs $(vimg "$T/vs4")
t "VEC seeded: same, sim"                              1 vref qs "$RUN" sim "$T/vw0" $(vimg "$T/vs4")
echo '# changed' >> "$Y/gold.py"
t "VEC seeded: a vec_src python file changed after sealing: vecs" 1 vref qs "$RUN" vecs $(vimg "$VS")
t "VEC seeded: same, sim"                              1 vref qs "$RUN" sim "$T/vw0" $(vimg "$VS")
t "VEC seeded: same, check"                            1 vref qs "$RUN" check "$W"
t "VEC seeded: same, verdict"                          1 vref qs "$RUN" verdict "$W" "$W" "$W" "$W"
cp "$T/gold.py.good" "$Y/gold.py"
t "VEC good: python file restored: vecs"               0 qs "$RUN" vecs $(vimg "$VS")
cp "$VS/img0/logits.txt" "$T/logits0.good"; sed -i '1s/^1/7/' "$VS/img0/logits.txt"
t "VEC seeded: a vector file changed between sim and verdict: verdict" 1 vref qs "$RUN" verdict "$W" "$W" "$W" "$W"
t "VEC seeded: same, check"                            1 vref qs "$RUN" check "$W"
cp "$T/logits0.good" "$VS/img0/logits.txt"
t "VEC good: vector file restored: verdict PASS"       0 qsvd "$W" "$W" "$W" "$W"
cp -r "$W" "$T/vw7"; sed -i '/^vec /d' "$T/vw7/g.saif.ok"
t "VEC seeded: a SAIF record without vector lines: verdict" 1 vref qs "$RUN" verdict "$T/vw7" "$T/vw7" "$T/vw7" "$T/vw7"
t "VEC seeded: same, check"                            1 vref qs "$RUN" check "$T/vw7"
cp -r "$W" "$T/vw8"; sed -i '/^vec img2 /s/ [0-9a-f]\{64\} / '"$(sealsha "$VS/img1")"' /' "$T/vw8/g.saif.ok"
t "VEC seeded: a SAIF record vector line with another seal: verdict" 1 vref qs "$RUN" verdict "$T/vw8" "$T/vw8" "$T/vw8" "$T/vw8"
t "VEC good: sim with SAIF g.saif in vw0"              0 qs env QB_FPGA_SAIF="$T/vw0/g.saif" "$RUN" sim "$T/vw0" $(vimg "$VS")
md5sum "$T/vw0/g.saif" "$T/vw0/g.saif.ok" > "$T/vw0.saif.md5"
for n in g n; do
    t "VEC seeded: SAIF run $n.saif with QB_FPGA_SIMV set" 1 vref qs env QB_FPGA_SIMV=-x QB_FPGA_SAIF="$T/vw0/$n.saif" "$RUN" sim "$T/vw0" $(vimg "$VS")
    t "VEC seeded: SAIF run $n.saif with QB_FPGA_VCS set"  1 vref qs env QB_FPGA_VCS=-y QB_FPGA_SAIF="$T/vw0/$n.saif" "$RUN" sim "$T/vw0" $(vimg "$VS")
    t "VEC seeded: SAIF run $n.saif, a changed vector file" 1 vref qs env QB_FPGA_SAIF="$T/vw0/$n.saif" "$RUN" sim "$T/vw0" $(vimg "$T/vs1")
    t "VEC seeded: SAIF run $n.saif, 2 images"         1 vref qs env QB_FPGA_SAIF="$T/vw0/$n.saif" "$RUN" sim "$T/vw0" "$VS/prog" "$VS/img0" "$VS/img1"
done
t "VEC seeded: the refused runs kept g.saif and g.saif.ok (md5)" 0 md5sum -c --quiet "$T/vw0.saif.md5"
t "VEC seeded: the refused first runs left no n.saif"  0 absent "$T/vw0/n.saif" "$T/vw0/n.saif.ok"
cp -r "$VS" "$T/vsx"; cp -r "$W" "$T/vw9"; qs "$RUN" vectors "$T/vs9" "$T/ck.pt" --images 0 1 3 > /dev/null
t "VEC seeded: an image dir swapped for another sealed one during the run" 1 vref qs env STUB_SIM_HOOK="cp '$T/vs9/img3/'* '$T/vsx/img2/'" QB_FPGA_SAIF="$T/vw9/g.saif" "$RUN" sim "$T/vw9" $(vimg "$T/vsx")
t "VEC seeded: the swap left no SAIF"                  0 absent "$T/vw9/g.saif" "$T/vw9/g.saif.ok"
md5sum "$T/vw0/route.dcp" > "$T/vw0.md5"; mkdir -p "$T/vw0/d.saif"
for n in route.dcp power.saif g.saif.ok d.saif .saif; do
    t "VEC seeded: QB_FPGA_SAIF=<dir>/$n: sim"         1 vref qs env QB_FPGA_SAIF="$T/vw0/$n" "$RUN" sim "$T/vw0" $(vimg "$VS")
done
t "VEC seeded: QB_FPGA_SAIF=route.dcp under qb_chip (no vec_*): sim" 1 vref env QB_FPGA_SAIF="$T/vw0/route.dcp" "$RUN" sim "$SO" $(img)
t "VEC seeded: the refused runs kept route.dcp"        0 md5sum -c --quiet "$T/vw0.md5"
t "VEC good: valid SAIF name, sealed: sim"             0 qs env QB_FPGA_SAIF="$T/vw0/h.saif" "$RUN" sim "$T/vw0" $(vimg "$VS")
sealsha "$VS/img0" > "$T/vs.seal0"
t "VEC seeded: vectors into an existing non-empty dir" 1 vref qs "$RUN" vectors "$VS" "$T/ck.pt"
t "VEC seeded: the refused vectors left the seal as it was" 0 bash -c "[ \"\$(sha256sum < '$VS/img0/vectors.seal' | cut -c1-64)\" = \"\$(cat '$T/vs.seal0')\" ]"
t "VEC seeded: vectors under a design without vec_*"   1 vref qf "$RUN" vectors "$T/vs5" "$T/ck.pt"
t "VEC seeded: vecs under a design without vec_*"      1 vref qf "$RUN" vecs $(vimg "$VS")
for x in vec_export vec_src vec_ckpt; do
    grep -v "^$x " "$QS" > "$T/qbad/no_$x.design"
    t "VEC seeded: description without $x: synth"      1 env QB_FPGA_DESIGN="$T/qbad/no_$x.design" "$RUN" synth "$T/qbad/run" xcstub 10
done
for x in 'vec_ckpt abc123' 'vec_export 1bad.mod'; do
    sed "s/^${x%% *} .*/$x/" "$QS" > "$T/qbad/bad_${x%% *}.design"
    t "VEC seeded: description with '$x': synth"       1 env QB_FPGA_DESIGN="$T/qbad/bad_${x%% *}.design" "$RUN" synth "$T/qbad/run" xcstub 10
done
{ cat "$QS"; echo 'vec_src ../x/*.py'; } > "$T/qbad/vecdots.design"
t "VEC seeded: description with a vec_src outside the tree: synth" 1 env QB_FPGA_DESIGN="$T/qbad/vecdots.design" "$RUN" synth "$T/qbad/run" xcstub 10

# ---- the real bench (Verilator, real vectors): 3 distinct images pass; its distinct-images check ($fatal, before any simulation)
# refuses equal img words in any format the bench reads equal (raw copy, CR, leading zeros, bits above 511), equal logits.txt with
# another img.txt, and an image dir without img.txt
if [ -n "${QB_TEST_PROG:-}" ] && [ -n "${QB_TEST_IMGS:-}" ] && [ -x "${QB_TEST_VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}" ]; then
    export VERILATOR=${QB_TEST_VERILATOR:-/workspace/eda/opt/verilator/bin/verilator}; unset STUB_SIM
    P=$QB_TEST_PROG; read -r I1 I2 I3 <<< "$QB_TEST_IMGS"; D=$T/real; mkdir -p "$T/nosched"; ln -sf "$I1/img.txt" "$I1/logits.txt" "$T/nosched/"
    # cpimg <img dir> <new dir> <sed script | -> : a copy of an image dir with the img.txt transformed (logits.txt / sched.txt copied)
    cpimg() { mkdir -p "$2"; cp "$1/logits.txt" "$1/sched.txt" "$2/"; case $3 in -) cp "$1/img.txt" "$2/img.txt" ;; *) sed "$3" "$1/img.txt" > "$2/img.txt" ;; esac; }
    cpimg "$I1" "$T/rawc" -;  cpimg "$I1" "$T/lzreal" 's/^/0/';  cpimg "$I1" "$T/crreal" '2s/$/\r/';  cpimg "$I1" "$T/hireal" 's/^/f/'
    cpimg "$I3" "$T/eqlg" -; cp "$I1/logits.txt" "$T/eqlg/logits.txt"                   # img.txt of image 3, logits.txt of image 1
    mkdir -p "$T/noimgreal"; cp "$I1/logits.txt" "$I1/sched.txt" "$T/noimgreal/"
    t "real good: rtlsim 3 distinct images"         0 "$RUN" rtlsim "$D" "$P" "$I1" "$I2" "$I3"
    t "real good: the PASS line has distinct 3"     0 grep -q '^QB_CHIP_TB images 3 done 3 .* distinct 3 PASS$' "$D/rtlsim/sim_chip_fpga_rtl.log"
    t "real good: rtlsim 1 image (nothing to compare)" 0 "$RUN" rtlsim "$D" "$P" "$I1"
    t "real seeded: rtlsim, the same image 3 times"  1 "$RUN" rtlsim "$D" "$P" "$I1" "$I1" "$I1"
    t "real seeded: rtlsim, image 1 repeated at the end" 1 "$RUN" rtlsim "$D" "$P" "$I1" "$I2" "$I1"
    t "real seeded: rtlsim, img0 and a raw copy"    1 "$RUN" rtlsim "$D" "$P" "$I1" "$I2" "$T/rawc"
    t "real seeded: rtlsim, img0 and a CR-on-one-line copy" 1 "$RUN" rtlsim "$D" "$P" "$I1" "$T/crreal"
    t "real seeded: rtlsim, img0 and a leading-zero copy" 1 "$RUN" rtlsim "$D" "$P" "$I1" "$I2" "$T/lzreal"
    t "real seeded: rtlsim, img0 and a copy with bits above 511 only" 1 "$RUN" rtlsim "$D" "$P" "$I1" "$T/hireal"
    t "real seeded: rtlsim, equal logits.txt, other img.txt" 1 "$RUN" rtlsim "$D" "$P" "$I1" "$T/eqlg"
    t "real seeded: the refusal is the bench's (names the images and why)" 0 grep -q 'have equal expected logits' "$D/rtlsim/sim_chip_fpga_rtl.log"
    t "real seeded: rtlsim, an image dir without img.txt" 1 "$RUN" rtlsim "$D" "$P" "$I1" "$T/noimgreal"
    t "real B2 seeded: rtlsim 0 images"            1 "$RUN" rtlsim "$D" "$P"
    t "real L4 seeded: image dir without sched.txt" 1 "$RUN" rtlsim "$D" "$P" "$T/nosched"
    # the write-back latency D the vectors were built for (prog/lat.txt, sched.txt 'D') must be the DUT's qb_top D
    mkdir -p "$T/latp" "$T/nolatp"; cp "$P"/* "$T/latp/"; cp "$P"/* "$T/nolatp/"; rm -f "$T/nolatp/lat.txt"
    awk '$1 == "D" { $2 = $2 + 1 } 1' "$P/lat.txt" > "$T/latp/lat.txt"
    cpimg "$I1" "$T/latimg" -; awk '$1 == "D" { $2 = $2 + 1 } 1' "$I1/sched.txt" > "$T/latimg/sched.txt"
    cpimg "$I1" "$T/nolatimg" -; awk '$1 != "D"' "$I1/sched.txt" > "$T/nolatimg/sched.txt"
    t "real seeded: rtlsim, prog lat.txt D + 1 (vectors of another latency)" 1 "$RUN" rtlsim "$D" "$T/latp" "$I1"
    t "real seeded: the refusal names the DUT's D"   0 grep -q 'lat.txt) != qb_top D' "$D/rtlsim/sim_chip_fpga_rtl.log"
    t "real seeded: rtlsim, prog without lat.txt"    1 "$RUN" rtlsim "$D" "$T/nolatp" "$I1"
    t "real seeded: rtlsim, an image's sched.txt D + 1" 1 "$RUN" rtlsim "$D" "$P" "$I2" "$T/latimg"
    t "real seeded: rtlsim, an image's sched.txt without D" 1 "$RUN" rtlsim "$D" "$P" "$T/nolatimg"
fi
echo "failed cases: $nbad"; [ $nbad = 0 ]
