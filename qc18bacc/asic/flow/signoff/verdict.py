#!/usr/bin/env python3
"""One machine verdict of a block run from its files alone (R92; run through signoff/verdict.sh, which supplies the
sign-off corners of the one corner table).  One line per gate, 'GATE <name> <corner|-> PASS|FAIL|MISSING <evidence>'
(FAIL: the evidence shows a violation or a stale file; MISSING: the evidence was never produced), a VERDICT line
naming the gates that did not pass, and the last line 'SIGNOFF <top> PASS|FAIL'; exit status 1 on FAIL.  Only PASS
passes: a missing file or count, or a file older than what it was made from, can never sign off.
The criteria of the tools' own gates are not repeated here: PrimeTime log evidence = common/env.sh qb_pt -check,
ICC2 step logs = common/env.sh qb_icc2 -check, Calibre results = signoff/calibre/cal.sh check, ETM scan =
signoff/etm/etmcheck.py.
The block's committed flow knob defaults (-k: its BLK_KNOBS line of run.sh knobs in an empty environment, common/env.sh
qb_committed_knobs) are what the Calibre deck edits / add-ons must be; -b names the block (its LVS source calibre/<blk>_src.spi).
Opt-in gates (OPT_IN: the column's act feedthrough gates, the act source's act_contract) are checked when the block
declares them (-g, its run.sh BLK_GATES) and also whenever the run has their evidence, so a block that has them cannot pass without them.
usage: verdict.py <run dir> <top> <flow dir> -b <blk> -k <committed BLK_KNOBS line> [-g <gate,...>] <corner> ..."""
import hashlib, os, re, subprocess, sys
run, top, flow = sys.argv[1:4]; corners = sys.argv[4:]; opt = {}
while corners[:1] in (['-b'], ['-k'], ['-g']) and len(corners) > 1: opt[corners[0]] = corners[1]; corners = corners[2:]
if '-b' not in opt or not opt.get('-k', '').startswith('BLK_KNOBS %s knobs ' % opt['-b']):
    sys.exit('usage: verdict.py <run dir> <top> <flow dir> -b <blk> -k <BLK_KNOBS <blk> knobs ... line> [-g <gate,...>] <corner> ...')
blk = opt['-b']; KNOBS = dict(w.split('=', 1) for w in opt['-k'].split()[6:])
OPT_IN = ('act_noise', 'abstract_abutment', 'act_contract')
optin = set(opt.get('-g', '').split(',')) - {''}
if optin - set(OPT_IN): sys.exit('verdict.py: unknown opt-in gate(s) %s (known: %s)' % (sorted(optin - set(OPT_IN)), ' '.join(OPT_IN)))
gates = []
def gate(name, corner, ok, evidence):   # ok: True / False / None (no evidence)
    st = 'MISSING' if ok is None else 'PASS' if ok else 'FAIL'
    gates.append((name, corner, st)); print('GATE %s %s %s %s' % (name, corner, st, evidence))
def have(p): return os.path.isfile(os.path.join(run, p))
def text(p):
    try:
        with open(os.path.join(run, p), errors='replace') as f: return f.read()
    except OSError: return ''
def sh(cmd, err=True):   # (exit status, output); err False: stdout alone, stderr dropped (a count of the command's own lines)
    r = subprocess.run(['bash', '-c', cmd], cwd=run, stdout=subprocess.PIPE, stderr=subprocess.STDOUT if err else subprocess.DEVNULL, universal_newlines=True)
    return r.returncode, r.stdout
def last(out, key):      # the last line starting with key ('' if none)
    l = [x for x in out.splitlines() if x.startswith(key)]
    return l[-1] if l else ''
def zeros(line, keys):   # None without the line, else: every '<key> N' is there and 0
    return None if not line else all(set(re.findall(r'\b%s (-?\d+)' % k, line)) == {'0'} for k in keys)
def pt_log(log, opt=''):   # common/env.sh qb_pt -check: completion line, exit status, errors (workers too), coupling annotated,
    if not have(log): return None, 'no ' + log   # QB_PT_SIGNOFF lines (but opt -nosignoff: the ETM session, R117)
    l = last(sh('. %s/common/env.sh; qb_pt -check %s %s' % (flow, opt, log))[1], 'PT_ERRORS ')
    return l.endswith(' evidence ok'), l
def icc2_log(step, done, sub=''):   # common/env.sh qb_icc2 -check of <sub>/<step>.log: exit status, '^Error' lines, the tool's
    log = os.path.join(sub, step + '.log')   # error count, done marker; and the exact marker line <done> (the label it is of)
    if not have(log): return None, 'no ' + log
    rc, out = sh('. %s/common/env.sh; qb_icc2 -check %s %s' % (flow, os.path.join(run, sub), step))
    l = last(out, 'ICC2_STEP '); d = done in text(log).splitlines()
    return rc == 0 and bool(l) and d, '%s: %s; "%s" %d' % (log, l or out.strip()[-160:], done, d)
# the label of out/ (common/block.sh blk_out): out/label.txt, and no unfinished label (out/label.new)
label = text('out/label.txt').strip(); pend = text('out/label.new').strip()
def blk_sh(cmd, err=True):   # a common/block.sh function on the run dir (its d, BLK_TOP)
    return sh('. %s/common/env.sh; . %s/common/block.sh; d=%s; BLK_TOP=%s; %s' % (flow, flow, run, top, cmd), err)
# Freshness, two kinds (R113).  md5_<step>: the content chain, authoritative (common/block.sh blk_chain_check: the step's
# record of the md5 of what it read and wrote, of the label of out/, = the files now; holds for a run dir copied without
# its file times, which can make a stale file look fresh to an mtime gate).  fresh_*: file times, kept as a second check
# of the links no step records (deck copy -> report, DEF -> abstract LEF, the LVS source chain) and of the order within
# a step's outputs; a copy without times can only fail them, never pass a stale file the md5 chain would catch.
def md5(step, corner):
    rc, out = blk_sh('blk_chain_check %s %s %s' % (step, corner, label or 'none'))
    gate('md5_' + step, corner, None if rc == 2 else rc == 0, last(out, 'CHAIN ') or out.strip()[-160:])
def fresh(name, corner, chain):   # every file exists and none is older than the one it was made from
    gone = [p for p in chain if not have(p)]
    if gone: return gate('fresh_' + name, corner, None, 'no ' + ', '.join(gone))
    t = [os.path.getmtime(os.path.join(run, p)) for p in chain]
    old = ['%s older than %s' % (b, a) for a, b, x, y in zip(chain, chain[1:], t, t[1:]) if y < x]
    gate('fresh_' + name, corner, not old, ', '.join(old) or ' -> '.join(chain))

# PrimeTime sign-off per corner: one QB_PT_SIGNOFF count per check (signoff/pt/common.tcl, blk.tcl), each 0, and
# the clock latency file of the chip top = the session's own QB_PT_LAT line (gate clk_lat)
# (noise is judged on the block's noise state: noise_undriven_ports / noise_undriven_pins = port-driven nets / driver pins
# without a holding model in it; tie_noise / tie_noise_unanalysed = the tie cells' load pins in their constant's region,
# detailed analysis (R125, signoff/pt/common.tcl qb_pt_tie_noise); opt-in act_noise = the column's act load pins on the
# QB5_FT driver, signoff/pt/col_blk.tcl; opt-in act_contract = the act source's act[b] against column 0's act-input record,
# driver, its input slews and the act wire, R138, signoff/pt/act_blk.tcl; their summary line as evidence)
PT = ('setup hold recovery removal max_transition max_capacitance clock_max_transition min_pulse_width min_period '
      'unannotated_pin_to_pin unconstrained_endpoints unclocked_inputs unclocked_register_pins loops unexpected_disabled_arcs floating_nets '
      'noise noise_undriven_ports noise_undriven_pins tie_noise tie_noise_unanalysed').split()
PT_OPT = {'act_noise': ('act_noise', 'act_noise_unanalysed'), 'act_contract': ('act_driver', 'act_slew', 'act_wire')}   # opt-in gate:
# its counts, gated when the gate is declared or any of them is logged
# sign-off limits (R99): the committed values, common/limits.txt (of the flow under test), against the session's
# QB_PT_LIMITS line (signoff/pt/blk.tcl: the values in force); an environment override of any of them fails
def num(x):   # a number, or the text itself (which then differs from any committed value)
    try: return float(x)
    except ValueError: return x
def limits_of(t):
    v = {}
    for l in t.splitlines():
        l = l.split('#')[0].split()
        if l: v[l[0]] = num(l[1])
    return v
LIMITS = limits_of(open('%s/common/limits.txt' % flow).read())
for c in corners:
    log, txt, spef, lib = 'pt_blk_%s.log' % c, 'pt_blk_%s.txt' % c, 'out/%s_%s_pt.spef.gz' % (top, c), 'out/etm/%s_%s.lib' % (top, c)
    gate('pt_log', c, *pt_log(log))
    l = last(text(log), 'QB_PT_LIMITS ').split()[1:]
    used = dict((k, num(x)) for k, x in zip(l[0::2], l[1::2])) if len(l) % 2 == 0 else {}
    diff = ['%s %s (committed %s)' % (k, used.get(k, 'missing'), LIMITS.get(k, 'none')) for k in sorted(set(LIMITS) | set(used)) if used.get(k) != LIMITS.get(k)]
    gate('limits', c, not diff if l else None, ('differ from common/limits.txt: ' + ', '.join(diff)) if diff and l else
         ' '.join(l) if l else 'no QB_PT_LIMITS line in ' + log)
    v = {}
    for l in text(log).splitlines():
        if l.startswith('QB_PT_SIGNOFF '):
            t = l.split()[1:]
            for k, x in zip(t[0::2], t[1::2]): v.setdefault(k, []).append(x)
    # (act_noise_unanalysed, R100: the act load pins on nets with an aggressor that PrimeTime gave no bump; without it the
    # act_noise count was over 0 analysed pins in 6 of 9 corners of r94 / r97)
    # (R119; round-19 finding [M] rgr: "min_period 0" of a design without a min_period check) a count n/a passes only with
    # the session's reason, its "QB_PT_NA <key> <reason>" line (signoff/pt/common.tcl qb_pt_na), which is the evidence
    # (R121; round-20 finding: any reason passed) a reason that the coverage has no check of the type: no row or Total 0
    # (common/env.sh qb_pt_na_keys, the same pattern)
    na = dict((m.group(1), m.group(0)[len('QB_PT_NA %s ' % m.group(1)):]) for m in
              (re.match(r'^QB_PT_NA (\S+) report_analysis_coverage: (?:no \1 check|\1 total 0 )(?:.*)$', l) for l in text(log).splitlines()) if m)
    for k in PT + [k for g, ks in PT_OPT.items() if g in optin or set(ks) & set(v) for k in ks]:
        if v.get(k) == ['n/a']:
            gate(k, c, k in na, 'n/a (not applicable): %s' % na[k] if k in na else 'n/a without a QB_PT_NA %s line of a type with no check (no coverage row / Total 0) in %s' % (k, log))
            continue
        gate(k, c, v[k] == ['0'] if k in v else None,
             'violators %s%s' % (' '.join(v[k]), '; ' + last(text(txt), k + ' ') if last(text(txt), k + ' ') else '') if k in v else 'no QB_PT_SIGNOFF %s count in %s' % (k, log))
    # (R107; hunt round 11 on d1978e1: a QB_PT_SIGNOFF count of a new key, e.g. from a block hook, was never gated) every
    # key the session logged is a known one, until a new one is added to PT / PT_OPT deliberately
    unk = sorted(set(v) - set(PT) - {k for ks in PT_OPT.values() for k in ks})
    gate('pt_signoff_keys', c, not unk if v else None, ('QB_PT_SIGNOFF keys not gated here: ' + ', '.join('%s %s' % (k, ' '.join(v[k])) for k in unk))
         if unk else '%d keys, all gated' % len(v) if v else 'no QB_PT_SIGNOFF line in ' + log)
    # the chip top's clock latency (signoff/pt/common.tcl qb_pt_lat): out/clk_lat_<c>.txt holds the "p50 min max" this
    # sign-off session logged as written (a later setup-only or foreign session must not have replaced them)
    lf = 'out/clk_lat_%s.txt' % c; got = text(lf).split()
    m = [x for x in (re.match(r'QB_PT_LAT %s L (\S+) min (\S+) max (\S+) .* written to %s$' % (re.escape(c), re.escape(lf)), l)
                     for l in text(log).splitlines()) if x]
    gate('clk_lat', c, got == list(m[-1].groups()) if m and have(lf) else None,
         '%s "%s", %s logged "%s"' % (lf, ' '.join(got) if have(lf) else 'missing', log, ' '.join(m[-1].groups()) if m else
                                      'no QB_PT_LAT %s ... written to %s line' % (c, lf)))
    m = re.search(r'spef_nets total (\d+) rc_network (\d+) coupled_network (\d+) not_annotated (\d+) \(driverless (\d+) loadless (\d+) pin_to_pin (-?\d+)\)', text(txt))
    n = [int(x) for x in m.groups()] if m else []
    gate('annotation', c, n[0] == n[1] + n[2] + n[3] and n[2] > 0 and n[3] == n[4] + n[5] and n[6] == 0 if m else None,
         m.group(0) if m else 'no spef_nets line in ' + txt)
    l = last(text(txt), 'dont_use post_%s ' % c)
    gate('dont_use', c, zeros(l, ('usable', 'design_cells')), l or 'no dont_use post_%s line in %s' % (c, txt))
    fresh('spef', c, ['out/%s.v' % top, 'out/%s_fill.def' % top, spef])
    fresh('pt', c, [spef, txt, log])
    md5('pt', c)
    # ETM of the corner: extraction log evidence + its own markers, the model files, the scan of signoff/etm/etmcheck.py
    # (the warning lines: common/block.sh blk_etm_warnings, its stdout alone, R122; round-21 finding: stderr was merged in,
    # so a stray line of sourcing env.sh / block.sh counted as a warning; its exit status 0 / 1 = found / none, else error;
    # R127: MEXT-6/80/81/97 anywhere and every extract_model warning signoff/etm/warn_allow.txt does not list)
    e = 'etm_%s.log' % c; et = text(e); ok, l = pt_log(e, '-nosignoff')
    done = ('QB_ETM_DONE %s' % c) in et.splitlines(); wrc, w = blk_sh('blk_etm_warnings %s' % e, False); bad = len(w.splitlines())
    gate('etm_log', c, ok and done and not bad and wrc in (0, 1) if ok is not None else None,
         '%s; QB_ETM_DONE %d; MEXT-6/80/81/97 or unlisted extract_model warning lines %d%s' % (
             l, done, bad, ('; first: ' + w.splitlines()[0][:120]) if bad else '' if wrc in (0, 1) else '; blk_etm_warnings exit status %d' % wrc))
    db = lib[:-4] + '_lib.db'
    rc, out = sh('%s -I %s/signoff/etm/etmcheck.py %s' % (sys.executable, flow, lib)) if have(lib) else (None, '')
    gate('etmcheck', c, rc == 0 and have(db) if have(lib) else None, '%s; %s %d' % (last(out, 'ETMCHECK %s ' % lib) or out.strip()[-160:] or 'no ' + lib, db, have(db)))
    # (the .db in the chain, R104: extract_model writes .lib, then .db, then qb_etm_ref the _ref.txt; before, the .db
    # was only required to exist, so one of an earlier session passed; R119: then the session's log, which ends last)
    # (md5_etm: the etm chain line has the log too, R119, common/block.sh blk_post: the etm_log gate above judges it)
    fresh('etm', c, [log, lib, db, lib[:-4] + '_ref.txt', e])
    md5('etm', c)

# ICC2 gates recorded in summary.txt: dont_use of every step, the name / load gate of every ECO round, the abstract
s = text('summary.txt'); sl = s.splitlines()
def latest(head):   # the index of the last summary.txt line whose first words are head (None: no such line)
    x = [i for i, l in enumerate(sl) if l.split()[:len(head)] == head]
    return x[-1] if x else None
# The gate lines of an ICC2 step are read from the attempt whose outputs are current (R127; round-25 finding: the last
# matching line was read whichever attempt wrote it, so a later failed attempt's line, or an earlier one's, decided a
# gate of the current layout): the step's latest completion record "icc2_done <step> <label>" (common/env.sh qb_icc2,
# written when the step passed; the record flow_snapshot judges, R118 / R119) and the lines its attempt wrote before it,
# i.e. after the last icc2_done or BLK_KNOBS line (common/block.sh blk_main: a new step instance) before the record.
# (lab None: the step's latest record of any label: the abstract, whose label abstract_label judges)
def attempt(step, lab=None):   # (the attempt's lines as one text, evidence); text None: no record
    h = ['icc2_done', step] + ([lab] if lab else []); i = latest(h)
    if i is None: return None, 'no "%s" record in summary.txt' % ' '.join(h)
    j = max([k for k in range(i) if sl[k].startswith(('icc2_done ', 'BLK_KNOBS '))], default=-1)
    return '\n'.join(sl[j + 1:i]), 'summary.txt lines %d..%d (the attempt of the last %s)' % (j + 2, i, ' '.join(h))
def att_last(step, lab, rx):   # the attempt's last line matching rx (re.M) and its evidence: (match or None, evidence)
    t, ev = attempt(step, lab)
    m = list(re.finditer(rx, t, re.M)) if t is not None else []
    return (m[-1] if m else None), ev
# dont_use of the labels out/ was built through (icc2/common.tcl qb_done: "dont_use <label> ..."): init .. route, then the
# ECO labels eco, eco2, ... up to the label of out/; the latest line of each, which must be there (R109; hunt round 12:
# the latest line of every tag counted, so a later round's attempt that never became the label of out/, or a label of an
# earlier layout, could fail or pass a clean label, and a label of the chain without a line passed; R107: one line per tag)
def eco_chain(lab):   # the ECO labels up to lab (route: none); None for a label of no known form
    m = re.match(r'^eco(\d*)$', lab)
    return [] if lab == 'route' else None if not m else ['eco'] + ['eco%d' % k for k in range(2, int(m.group(1) or 1) + 1)]
chain = eco_chain(label)
def step_of(lab): return 'eco' if lab.startswith('eco') else lab   # the ICC2 step that makes a label of out/'s chain
want = ['init', 'floorplan', 'place', 'cts', 'route'] + (chain or [])
du = dict((k, att_last(step_of(k), k, r'^dont_use %s .*$' % k)) for k in want)
du = dict((k, m.group(0)) for k, (m, _) in du.items() if m)
du_bad = ['%s: %s' % (k, du[k] if k in du else 'no line of its current attempt') for k in want if k not in du or not zeros(du[k], ('usable', 'design_cells'))]
gate('dont_use_icc2', '-', not du_bad if chain is not None else None,
     ('labels %s, latest line each; %s' % (' '.join(want), ' | '.join(du_bad) or du['route'])) if chain is not None else
     'label of out/ %s is not route / eco<n>' % (label or 'missing'))
gate('out_label', '-', bool(label) and not pend, 'out/label.txt %s, out/label.new %s' % (label or 'missing', pend or 'none'))
# the port gate re-run here (R122; round-21 finding: it was inferred from out/label.txt, which blk_out writes after its
# portcheck): common/block.sh blk_portcheck (signoff/portcheck.py) of out/<top>.v against the DC netlist of the run's
# synthesis tag (summary.txt, last "init inputs syn <tag>" line; blk_input: its md5 must still be the recorded one)
syn = (last(s, 'init inputs syn ').split()[3:4] or [''])[0]
if re.fullmatch(r'[A-Za-z0-9_.-]+', syn) and have('out/%s.v' % top):
    rc, out = blk_sh('BLK_SYN=%s; blk_portcheck' % syn)
    gate('portcheck', '-', rc == 0, ' | '.join(x for x in out.splitlines() if x.startswith(('PORTCHECK', 'BLK_FAIL')))[:400] or out.strip()[-160:])
else: gate('portcheck', '-', None, 'no out/%s.v or no synthesis tag ("init inputs syn <tag>") in summary.txt' % top)
# the name / load gate of every ECO round of out/'s chain (icc2/eco.tcl "<label> eco names ..."): the latest line of each
# label (a failed earlier attempt of a round is not the layout); R117 (round-17 finding: only the round that built the
# label of out/ was gated, so an earlier round's missing / mismatched objects passed under a later round)
EN = ('missing', 'load_mismatch', 'record_mismatch', 'unparsed')
en = [(lab, [m.group(0)] if m else []) for lab, (m, _) in ((lab, att_last('eco', lab, r'^%s eco names .*$' % lab)) for lab in chain or [])]
if label == 'route': gate('eco_names', '-', True, 'label of out/ = route (no ECO round)')
elif chain is None: gate('eco_names', '-', None, 'label of out/ %s is not route / eco<n>' % (label or 'missing'))
else:
    bad = ['%s: %s' % (lab, ls[-1] if ls else 'no "%s eco names" line in summary.txt' % lab) for lab, ls in en if ls and not zeros(ls[-1], EN)]
    gone = [lab for lab, ls in en if not ls]
    gate('eco_names', '-', False if bad else None if gone else True,
         ' | '.join(bad + ['no "%s eco names" line of the current icc2_done eco %s attempt in summary.txt' % (lab, lab) for lab in gone]) or ' | '.join(ls[-1] for _, ls in en))
# place-and-route gates (icc2/common.tcl qb_track_check, qb_legality, qb_route_close; the last ECO round's route gate under
# the label of out/): a database made before a gate existed has no line, which is MISSING
def pnr(name, what, rx, ok, step, lab):   # the last line in the gate's own format of the current attempt of step / lab
    m, ev = att_last(step, lab, rx)
    gate(name, '-', bool(ok(m)) if m else None, m.group(0) if m else 'no "%s" gate line in %s' % (what, ev))
pnr('pnr_tracks', 'floorplan tracks ok|FAIL', r'^floorplan tracks (\S+) row_origin .*$', lambda m: m.group(1) == 'ok', 'floorplan', 'floorplan')
# (route and the ECO label of out/, R107: hunt round 11 on d1978e1, nothing checked legality after route_opt / the fillers,
# and the verdict read place / cts only; the ECO round's line is its legality after place_eco_cells, icc2/eco.tcl)
# (R111; hunt round 13 on 1940fd4) every ECO label of out/'s chain, not only the label of out/: its line after
# place_eco_cells (pnr_legality_eco) and its "<label>_filled" line after route_eco + the refill (pnr_legality_eco_filled)
LEG = r'^%s check_legality: total (\S+) violations, cell overlaps (\S+), unplaced cells (\S+), verdict (\S+)$'
def legal(m): return m.groups() == ('0', '0', '0', 'succeeded')
for st in ('place', 'cts', 'route'):
    pnr('pnr_legality_' + st, st + ' check_legality: total / cell overlaps / unplaced cells / verdict', LEG % st, legal, st, st)
for name, suf in ((('eco', ''), ('eco_filled', '_filled')) if label != 'route' else ()):
    ls = [(lab + suf, att_last('eco', lab, LEG % re.escape(lab + suf))) for lab in chain or []]
    bad = ['%s: %s' % (st, m.group(0) if m else 'no "%s check_legality" line in %s' % (st, ev)) for st, (m, ev) in ls if not m or not legal(m)]
    gate('pnr_legality_' + name, '-', not bad if chain else None, '; '.join(bad) or ' | '.join(m.group(0) for _, (m, _) in ls) if chain else
         'label of out/ %s is not eco<n>' % (label or 'missing'))
for name, lab in [('pnr_route_gate', 'route')] + ([('pnr_eco_gate', label or 'eco')] if label != 'route' else []):
    pnr(name, lab + ' gate: ... closure pass(es): PASS|FAIL', r'^%s gate: check_routes .*; check_lvs .* closure pass\(es\): (PASS|FAIL.*)$' % re.escape(lab),
        lambda m: m.group(1) == 'PASS', step_of(lab), lab)
# PG connectivity of route and of the ECO label of out/ (R109, icc2/common.tcl qb_pg_connect)
for name, lab in [('pnr_pg_route', 'route')] + ([('pnr_pg_eco', label or 'eco')] if label != 'route' else []):
    pnr(name, lab + ' pg_connectivity: ... PASS|FAIL', r'^%s pg_connectivity: .*: (PASS|FAIL.*)$' % re.escape(lab), lambda m: m.group(1) == 'PASS', step_of(lab), lab)
for k in ('lef', 'obs', 'abutment', 'pg_pins'):
    l = last(attempt('abstract')[0] or '', 'abstract %s ' % k)
    if k == 'abutment' and not l and 'abstract_abutment' not in optin: continue   # opt-in (icc2/abstract.tcl P(ABUT_PAIR))
    n = re.findall(r'\b(?:bad|missing) (-?\d+)', l)
    # (abutment, R114; hunt round 15 on f8f6eee: "ok 0 bad 0" of a P(ABUT_PAIR) that matched no port passed) at least one pair
    more = k != 'abutment' or int((re.findall(r'\bpairs ok (\d+)', l) or ['0'])[0]) > 0
    # (lef, R115; round-16 hunt: abstract.tcl failed on it, the verdict did not check it) one signal PIN per signal port
    pins = re.findall(r'\bsignal PIN (\d+) \(ports (\d+)\)', l)
    more = more and (k != 'lef' or (len(pins) == 1 and pins[0][0] == pins[0][1]))
    gate('abstract_' + k, '-', set(n) == {'0'} and more if l else None, l or 'no "abstract %s" line in %s' % (k, attempt('abstract')[1]))
# The ICC2 step logs of out/'s label chain (R111; hunt round 13 on 1940fd4: only the abstract's was checked, and an
# ICC2 step saves its label (qb_done) before qb_icc2 judges the step, so a step that failed on an error under redirect,
# seen only in its QB_ICC2_MSG count, left a label that the next steps built on): init .. route in the run dir, the ICC2
# eco step of each ECO label of the chain from its round record out/eco/<label>/ (common/block.sh blk_eco), the outputs
# and extract of the label of out/ (their done marker names it), the abstract (its label: abstract_label below).
# Gate icc2_log, "corner" = the step or ECO label.  And (R126; before, the logs were in no record) the step's content
# record (common/block.sh blk_icc2_chain: "chain icc2 <corner> label <label>", run script, log, exit record) of the label
# its done marker names holds: blk_chain_check icc2 <corner> <label>; no record is MISSING
for c, st, lab, done, sub in ([(x, x, x, 'QB_ICC2_DONE ' + x, '') for x in ('init', 'floorplan', 'place', 'cts', 'route')] +
                              [(x, 'eco', x, 'QB_ICC2_DONE eco label ' + x, 'out/eco/' + x) for x in chain or []] +
                              [(x, x, label, 'QB_ICC2_DONE %s label %s' % (x, label), '') for x in ('outputs', 'extract', 'abstract')]):
    ok, ev = icc2_log(st, done, sub)
    rc, out = blk_sh('blk_chain_check icc2 %s %s' % (c, lab or 'none'))
    gate('icc2_log', c, None if ok is None or rc == 2 else ok and rc == 0, '%s; %s' % (ev, last(out, 'CHAIN ') or out.strip()[-160:]))
# (R113; hunt round 14 on f9f2580: a partial re-run place .. cts, then a pnr range from outputs, signed off the route
# label of the layout before, and nothing here saw the order) the steps of that chain completed in chain order: init <
# floorplan < place < cts < route < each ECO round < outputs < extract of the label of out/, by the completion record
# (common/env.sh qb_icc2 "icc2_done" lines, in summary.txt line order: content, not file times; common/block.sh
# blk_done_order); and the abstract of that label after its outputs (R114; a re-run fill / extract after views leaves the
# abstract valid, so abstract is ordered against outputs only)
if chain is None: gate('step_order', '-', None, 'label of out/ %s is not route / eco<n>' % (label or 'missing'))
else:
    rs = [blk_sh('blk_done_order %s' % o) for o in (' '.join(['%s:%s' % (x, x) for x in ('init', 'floorplan', 'place', 'cts', 'route')] +
                                                           ['eco:' + x for x in chain] + ['outputs:' + label, 'extract:' + label]),
                                                  'outputs:%s abstract:%s' % (label, label))]
    gate('step_order', '-', all(rc == 0 for rc, _ in rs), ' | '.join(last(out, 'BLK_ORDER ') or out.strip()[-160:] for _, out in rs))
# One flow snapshot (R115; round-16 hunt: nothing tied the steps of a run to one flow): every step's BLK_KNOBS line in
# summary.txt (common/block.sh blk_main: "BLK_KNOBS <blk> <step> <tag> flow <flow root> <name>=<value> ...") names the
# same flow root, this verdict's own; the steps whose outputs are judged here each have one (pnr, calibre, post, views;
# eco unless the label of out/ is route); and (R117; round-17 finding: only the root was checked, so a column run with
# knobs off their committed values, e.g. another QB_ICC2_BIN or QC_TOOLS, could pass) every line's knobs are the block's
# committed defaults (-k: the same names, each the same value).
# (R118, PI decision; round-18 finding: every BLK_KNOBS line ever written was judged, so a failed or superseded step with
# a non-default knob failed the run for good) The lines judged are those of the steps that produced the CURRENT
# artefacts: the step instance (its BLK_KNOBS line: every summary.txt line belongs to the last BLK_KNOBS line before it)
# of the latest record of each artefact of out/'s label chain, i.e. the last "icc2_done <step> <label>" line of init ..
# route, of the ICC2 eco of each ECO label and of outputs / extract / abstract of the label of out/, and the last "chain
# <step> <corner>" line of fill, extract, abstract, LVS / DRC / antenna and PT / ETM of every corner.  A recovery or
# control knob (CONTROL) set on such a step fails with its own message: a sign-off record is a from-scratch run with the
# committed settings (README "Sign-off scope").
CONTROL = ('QC_PNR_FROM', 'QC_PNR_TO', 'QC_ECO_OVERRIDE_STOP', 'QC_ECO_PT_ONLY')
own = []; cur = None
for i, l in enumerate(sl):
    if l.startswith('BLK_KNOBS '): cur = i
    own.append(cur)
recs = []
if chain is not None:
    recs = [('icc2_done %s %s' % sc, latest(['icc2_done', *sc])) for sc in [(x, x) for x in ('init', 'floorplan', 'place', 'cts', 'route')] +
            [('eco', x) for x in chain] + [(x, label) for x in ('outputs', 'extract', 'abstract')]] + \
           [('chain %s %s' % sc, latest(['chain', *sc])) for sc in [(x, '-') for x in ('fill', 'extract', 'abstract', 'lvs', 'drc', 'ant')] +
            [(x, c) for c in corners for x in ('pt', 'etm')]]
recs = [(n, i) for n, i in recs if i is not None]
noown = [n for n, i in recs if own[i] is None]
by = {}   # the BLK_KNOBS line index of a step instance -> the records it produced
for n, i in recs:
    if own[i] is not None: by.setdefault(own[i], []).append(n)
kn = dict((o, sl[o].split()) for o in by)
roots = sorted(set(os.path.realpath(w[5]) if len(w) > 5 and w[4] == 'flow' else '(no flow field)' for w in kn.values()))
steps = set(w[2] for w in kn.values() if len(w) > 2)
need = [x for x in ('pnr', 'eco', 'calibre', 'post', 'views') if x != 'eco' or label != 'route']
off, ctl = [], []
for o, w in sorted(kn.items()):
    st = '%s (summary.txt line %d)' % (w[2] if len(w) > 2 else '?', o + 1)
    got = dict(x.split('=', 1) if '=' in x else (x, '(no =)') for x in w[6:])
    d = sorted(k for k in set(got) | set(KNOBS) if got.get(k) != KNOBS.get(k))
    ctl += ['%s=%s on %s: not a sign-off record (a from-scratch run with the committed settings)' % (k, got.get(k, 'missing'), st) for k in d if k in CONTROL]
    d = [k for k in d if k not in CONTROL]
    if d: off.append('%s: %s' % (st, ' '.join('%s=%s (committed %s)' % (k, got.get(k, 'missing'), KNOBS.get(k, 'none')) for k in d[:4])))
gate('flow_snapshot', '-', roots == [os.path.realpath(flow)] and set(need) <= steps and not off and not ctl and not noown if recs else None,
     ('%s%ssteps %s of the %d current records ran from %s (this verdict: %s; needed: %s); knobs %s' % (
         ' | '.join(ctl) + '; ' if ctl else '', 'records before any BLK_KNOBS line: %s; ' % ' '.join(noown[:4]) if noown else '',
         ' '.join('%s@%d' % (w[2] if len(w) > 2 else '?', o + 1) for o, w in sorted(kn.items())), len(recs), ' | '.join(roots), os.path.realpath(flow), ' '.join(need),
         'not the committed defaults: ' + ' | '.join(off) if off else '= the committed defaults (%d) on all %d step lines' % (len(KNOBS), len(kn))))
     if recs else 'no record of a current artefact (icc2_done / chain line of out/\'s label chain) in summary.txt')
# The flow snapshot as deployed (R130; before, only common/regress.sh check re-verified a snapshot, so a column or act
# run whose snapshot or kit file changed after its deploy signed off): common/env.sh qb_snapshot_check of this verdict's
# flow (the one flow_snapshot requires of every step), its MANIFEST.md5 and its site / kit manifest now
rc, out = sh('. %s/common/env.sh; qb_snapshot_check' % flow, False)
sl_snap = [l for l in out.splitlines() if l.startswith('SNAPSHOT ')]
gate('snapshot_integrity', '-', rc == 0 and [l.split()[1:3] for l in sl_snap] == [['manifest', 'PASS'], ['site_now', 'PASS']],
     ' | '.join(sl_snap) or 'no qb_snapshot_check result: %s' % out.strip()[-160:])
# the content chain (R113, md5 above) of the fill and extract of the label of out/, and (R114) its abstract
md5('fill', '-'); md5('extract', '-'); md5('abstract', '-')
# the label the abstract was made from (icc2/abstract.tcl, its last summary line; R127: of its latest attempt) = the label of out/ (R99)
m, ev = att_last('abstract', None, r'^abstract label (\S+) done\b.*$')
gate('abstract_label', '-', m.group(1) == label if m else None,
     '%s; out/label.txt %s' % (m.group(0) if m else 'no "abstract label ... done" line in %s' % ev, label or 'missing'))
fresh('abstract', '-', ['out/%s.def.gz' % top, 'out/%s.lef' % top])

# Calibre on the filled GDS: cal.sh check (LVS CORRECT; the LVS run's ERC; DRC / antenna 0 results, every QB_ gate rule
# of the deck copy run); the block deck's own gate rules (drc_blk.sed) must be in the deck copy
cal = '%s/signoff/calibre' % flow
def named(deck, key):   # a file the deck copy names (summary report, LVS source): as written if absolute, else in the deck's dir
    m = re.search(r'^%s "(.*?)"' % key, text(deck), re.M)
    return os.path.join(os.path.dirname(deck), m.group(1)) if m else '%s: no %s' % (deck, key)
# (the fill chain, R104: out GDS -> Calibre's dummy metal DM.gds -> merged metal-filled GDS -> dummy OD / PO DODPO.gds ->
# merged GDS of LVS / DRC / antenna; before, DM.gds, which fill_def.py reads, was in no chain)
g = ['out/%s.gds' % top, 'calibre/fill/DM.gds', 'calibre/fill/%s_fill.gds' % top, 'calibre/odpo/DODPO.gds', 'calibre/odpo/%s_fill.gds' % top]
# (lvs_erc: the ERC of the LVS run, cal.sh check erc on its summary and signoff/calibre/erc_allow.txt)
# and Calibre's own exit status of that run (R115; round-16 hunt: the reports alone were judged): the one "Exit status"
# line of its /usr/bin/time -v record cal_<mode>.time (cal.sh), 0 and (R118) no signal termination (common/env.sh
# qb_time_rc), the record not older than the deck copy
def cal_exit(d, dm):
    t = 'calibre/%s/cal_%s.time' % (d, dm); dk = 'calibre/%s/deck.%s' % (d, dm)
    if not have(t): return False, 'no ' + t
    x = sh('. %s/common/env.sh; qb_time_rc %s' % (flow, t))[1].strip()
    old = os.path.getmtime(os.path.join(run, t)) < os.path.getmtime(os.path.join(run, dk))
    # (the evidence states the reason it fails: R115 follow-up, a stale record said only "exit status 0")
    return x == '0' and not old, '%s exit status %s%s' % (t, x or 'none', ', older than the deck copy %s (not this run\'s record)' % dk if old else '')
for name, mode, d, dm in (('lvs', 'lvs', 'lvs', 'lvs'), ('lvs_erc', 'erc', 'lvs', 'lvs'), ('drc', 'drc', 'drcb', 'drc'), ('antenna', 'ant', 'ant', 'ant')):
    deck = 'calibre/%s/deck.%s' % (d, dm)
    rc, out = sh('bash %s/cal.sh check %s %s %s/calibre/%s' % (cal, mode, top, run, d))
    res = last(out, 'CAL36_RESULT '); fails = [x for x in out.splitlines() if x.startswith('CAL36_FAIL')]
    xok, xev = cal_exit(d, dm) if have(deck) else (False, '')
    gate(name, '-', rc == 0 and ' PASS ' in res and xok if have(deck) else None, ' | '.join([res, xev] + fails))
    # (lvs: the extracted layout netlist svdb/<top>.sp, which cal.sh lvs_ports reads, between the deck copy and the report, R104)
    fresh('gds_fill_' + name, '-', g + [deck] + (['calibre/lvs/svdb/%s.sp' % top, 'calibre/lvs/lvs.rep'] if mode == 'lvs' else
                                        [named(deck, 'ERC SUMMARY REPORT' if mode == 'erc' else 'DRC SUMMARY REPORT')]))
qb = lambda t: set(re.findall(r'^(QB_[A-Za-z0-9_.]*) *\{', t, re.M))
want = qb(open('%s/drc_blk.sed' % cal).read()); got = qb(text('calibre/drcb/deck.drc'))
gate('drc_qb_rules', '-', bool(want) and want <= got if have('calibre/drcb/deck.drc') else None, 'block deck gate rules %s, in the deck copy %s' % (sorted(want), sorted(got)))
# the executed rule checks of DRC / antenna (R127; round-25 finding: only the regression compared them, with its
# reference) = the count signoff/calibre/rulechecks.txt commits for the run's deck edit record (common/block.sh blk_rulechecks)
rc, out = blk_sh('blk_rulechecks drcb:drc ant:ant')
for d, mode in (('drcb', 'drc'), ('ant', 'ant')):
    l = last(out, 'RULECHECKS %s ' % mode)
    gate('rulechecks', mode, l.split()[2:3] == ['PASS'] if have('calibre/%s/deck.%s' % (d, mode)) else None,
         l or out.strip()[-160:] or 'no RULECHECKS %s line' % mode)
fresh('gds_fill_def', '-', g[:2] + ['out/%s_fill.def' % top])
for x in ('lvs', 'drc', 'ant'): md5(x, '-')   # (the content chain of the Calibre runs, R113)
# the deck copies (R106): per mode the edits / add-ons cal.sh applied (its deck_edits.txt, not older than the deck copy) =
# the block's committed defaults (-k; fill / odpo: and the run's chip window calibre/die_window.sed, four VARIABLE lines),
# and the layout the deck reads (every LAYOUT PATH / LAYOUT PRIMARY line) = the input of that mode in the chain above
def path_is(p, rel): return os.path.realpath(p) == os.path.realpath(os.path.join(run, rel))
def deck_lines(deck, key): return re.findall(r'^%s\s+"(.*?)"' % key, text(deck), re.M)
win = 'calibre/die_window.sed'
WIN = re.compile(r'^s#\^VARIABLE (xLB|yLB|xRT|yRT) \.\*#VARIABLE \1 (-?[0-9.]+)#$')
# (its sed lines; R109: + one "#@expect" line of each result, which cal.sh check deck holds against the deck copy)
wl = [l for l in text(win).splitlines() if not l.startswith('#@expect ')]
# (R118; round-18 finding: the window was never compared with the layout) its values = the DIEAREA of the DEF of out/ now
# (common/block.sh blk_die_window, as the fill step wrote it; and the fill record has the window file, md5_fill)
wv = dict(m.groups() for m in map(WIN.match, wl) if m)
wrc, wout = blk_sh('blk_die_window out/%s.def.gz' % top)
die = dict(zip(('xLB', 'yLB', 'xRT', 'yRT'), wout.split())) if wrc == 0 and len(wout.split()) == 4 else 'no DIEAREA'
win_ok = sorted(m.group(1) if m else '' for m in map(WIN.match, wl)) == ['xLB', 'xRT', 'yLB', 'yRT'] and \
    len([l for l in text(win).splitlines() if l.startswith('#@expect ^VARIABLE ')]) == 4 and wv == die
win_ev = '4 VARIABLE lines = the DEF DIEAREA %s: %s' % (die if isinstance(die, str) else ' '.join(die[k] for k in ('xLB', 'yLB', 'xRT', 'yRT')), win_ok)
for mode, sub, layout, edits in (('fill', 'fill', g[0], {'QB55_FILL_SED': 'BLK_FILL_SED', 'QB55_WINDOW': win}),
                                 ('odpo', 'odpo', g[2], {'QB77_ODPO_SED': 'BLK_ODPO_SED', 'QB55_WINDOW': win}),
                                 ('lvs', 'lvs', g[4], {'QB36_LVS_SED': 'BLK_LVS_SED', 'QB36_LVS_EXTRA': 'QB36_LVS_EXTRA', 'QB36_HCELL': 'QB36_HCELL'}),
                                 ('drc', 'drcb', g[4], {'QB36_DRC_SED': 'BLK_DRC_SED'}), ('ant', 'ant', g[4], {'QB36_ANT_SED': 'BLK_ANT_SED'})):
    deck, rec = 'calibre/%s/deck.%s' % (sub, mode), 'calibre/%s/deck_edits.txt' % sub
    if not have(deck): gate('deck_' + mode, '-', None, 'no ' + deck); continue
    w = text(rec).split(); got = dict(x.split('=', 1) for x in w[2:] if '=' in x)
    bad = ['%s %s (committed %s)' % (v, got.get(v, 'missing'), KNOBS.get(k, 'none')) for v, k in edits.items()
           if k != win and got.get(v) != KNOBS.get(k)]
    if win in edits.values() and not (path_is(got.get('QB55_WINDOW', ''), win) and win_ok): bad.append('QB55_WINDOW %s (the run\'s %s, %s)' % (got.get('QB55_WINDOW', 'missing'), win, win_ev))
    if w[:2] != ['deck_edits', mode] or set(got) != set(edits): bad.append('%s: %s' % (rec, ' '.join(w[:2] + sorted(got)) if w else 'none'))
    elif os.path.getmtime(os.path.join(run, rec)) < os.path.getmtime(os.path.join(run, deck)): bad.append('%s older than %s' % (rec, deck))
    lp, pr = deck_lines(deck, 'LAYOUT PATH'), deck_lines(deck, 'LAYOUT PRIMARY')
    if not lp or not all(path_is(x, layout) for x in lp) or set(pr) != {top}: bad.append('LAYOUT PATH %s PRIMARY %s (want %s, %s)' % (lp, pr, layout, top))
    # (R109) the edits took effect: every #@expect / #@absent line of the recorded sed files holds in the deck copy
    rc, out = sh('bash %s/cal.sh check deck %s %s/calibre/%s' % (cal, top, run, sub))
    if rc != 0: bad.append(last(out, 'CAL_DECK ') or out.strip()[-160:])
    gate('deck_' + mode, '-', not bad, '; '.join(bad) or '%s = committed defaults; LAYOUT %s %s; %s' % (' '.join(w[2:]), layout, top, last(out, 'CAL_DECK ')))
# the LVS source (R106): the deck's SOURCE PATH = the run's calibre/<blk>_src.spi (SOURCE PRIMARY <top>), built from
# out/<top>_pg.v as it is now (signoff/calibre/lvs_src.sh records the md5 of the netlist it read), which (R114; hunt round
# 15 on f8f6eee: _pg.v was in no outputs record) is the outputs of the label of out/ (common/block.sh blk_out_check: the
# netlist / DEF / PG netlist md5 of its outputs_md5 line)
src, srec = 'calibre/%s_src.spi' % blk, 'calibre/%s_src.inputs.txt' % blk
sp, spr = deck_lines('calibre/lvs/deck.lvs', 'SOURCE PATH'), deck_lines('calibre/lvs/deck.lvs', 'SOURCE PRIMARY')
pg = 'out/%s_pg.v' % top
pg_md5 = hashlib.md5(open(os.path.join(run, pg), 'rb').read()).hexdigest() if have(pg) else 'none'
r = [l.split() for l in text(srec).splitlines() if l.strip()]
orc, oout = blk_sh('blk_out_check %s' % (label or 'none'))
bad = ([] if sp and all(path_is(x, src) for x in sp) and set(spr) == {top} else ['SOURCE PATH %s PRIMARY %s (want %s, %s)' % (sp, spr, src, top)]) + \
      ([] if len(r) == 1 and len(r[0]) == 4 and r[0][0] == 'input' and path_is(r[0][1], pg) and r[0][2:] == ['md5', pg_md5] else
       ['%s %s (want one line: input %s md5 %s)' % (srec, ' | '.join(' '.join(x) for x in r) or 'none', pg, pg_md5)]) + \
      ([] if orc == 0 else [last(oout, 'OUT_MD5 ') or oout.strip()[-160:]])
gate('lvs_source_netlist', '-', not bad if have('calibre/lvs/deck.lvs') else None,
     '; '.join(bad) or '%s from %s md5 %s; %s' % (src, pg, pg_md5, last(oout, 'OUT_MD5 ')))
fresh('lvs_source', '-', [pg, named('calibre/lvs/deck.lvs', 'SOURCE PATH'), srec, 'calibre/lvs/lvs.rep'])

def names(st):   # gate names of one status, corners grouped: noise@ml,ml_rcb
    d = {}
    for n, c, s in gates:
        if s == st: d.setdefault(n, []).append(c)
    return ' '.join(n if c == ['-'] else '%s@%s' % (n, ','.join(c)) for n, c in d.items()) or 'none'
n = {st: sum(s == st for _, _, s in gates) for st in ('PASS', 'FAIL', 'MISSING')}
ok = bool(corners) and n['PASS'] == len(gates)
print('VERDICT %s gates %d pass %d fail %d missing %d; FAIL: %s; MISSING: %s; opt-in declared: %s' % (top, len(gates), n['PASS'], n['FAIL'], n['MISSING'], names('FAIL'), names('MISSING'), ' '.join(sorted(optin)) or 'none'))
print('SIGNOFF %s %s' % (top, 'PASS' if ok else 'FAIL'))
sys.exit(0 if ok else 1)
