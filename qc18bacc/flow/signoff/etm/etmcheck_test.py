#!/usr/bin/env python3
"""Tests of the arcs gate of signoff/etm/etmcheck.py (R137: an input passes with setup + hold or recovery + removal arcs
from a clock pin, nothing else).  Runs etmcheck.py on .lib / _ref.txt pairs it writes to a temporary directory (TMPDIR)
and checks its exit status and its arcs lines; prints one TEST line per case and exits 1 on any failed case.
  synthetic (always): a minimal ETM (clock clk, output q with max / min clock -> out arcs) with one input x whose timing
             groups differ per case: setup + hold from clk, recovery + removal from clk (pass); none, recovery only,
             setup + removal, recovery + removal from the data input d (fail)
  real (with <etm.lib>, a PrimeTime ETM with its _ref.txt): its own etmcheck arcs result must have 0 bad arcs and count
             every input whose only check arcs are recovery / removal (found in the file, no names given) as async_in;
             then, for each such input, two copies must fail on that pin: its timing groups removed, and their related
             pin set to a non-clock input of the file.  Kit-derived content: the copies stay in TMPDIR on the build host.
usage: etmcheck_test.py [<etm.lib>]"""
import os, re, subprocess, sys, tempfile
ETMCHECK = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'etmcheck.py')
fails = 0

def run(lib):   # (exit status, stdout) of etmcheck.py on lib
    r = subprocess.run([sys.executable, '-I', ETMCHECK, lib], capture_output=True, text=True)
    return r.returncode, r.stdout

def case(name, lib, want_rc, must):   # one TEST line; want_rc None: any exit status; must: regexps etmcheck's output matches
    global fails
    rc, out = run(lib)
    bad = [m for m in must if not re.search(m, out)]
    ok = want_rc in (None, rc) and not bad
    fails += not ok
    arcs = ' | '.join(l[len('ETMCHECK '):] for l in out.splitlines() if re.match(r'ETMCHECK (arcs:|arcs +\d)', l))
    print('TEST %s %s: exit %d (want %s) %s%s' % ('PASS' if ok else 'FAIL', name, rc, 'any' if want_rc is None else want_rc,
                                                 arcs, '; missing ' + ', '.join(bad) if bad else ''))

TABLE = '''rise_constraint( t ){
 index_1 ( "0.0, 0.1");
 index_2 ( "0.0, 0.1");
 values ( "0.1, 0.1", "0.1, 0.1");
}'''
def timing(rel, tt, extra=''):
    return 'timing () {\n related_pin : "%s" ;\n timing_type : %s ;\n%s%s\n}\n' % (rel, tt, extra, TABLE)
def synthetic(d, name, x_arcs):   # writes <d>/<name>.lib + _ref.txt; x_arcs: [(related pin, timing_type)] of input x
    pins = [('clk', 'input', 'clock : true ;\n', ''),
            ('d', 'input', '', timing('clk', 'setup_rising') + timing('clk', 'hold_rising')),
            ('x', 'input', '', ''.join(timing(r, tt) for r, tt in x_arcs)),
            ('q', 'output', '', timing('clk', 'rising_edge') + timing('clk', 'rising_edge', ' min_delay_flag : true ;\n'))]
    body = ''.join('\n pin("%s") {\n direction : %s ;\n %scapacitance : 0.001000 ;\n%s%s}\n'
                   % (p, dr, ck, ' max_transition : 0.500000 ;\n' if dr == 'input' else '', ar) for p, dr, ck, ar in pins)
    lib = os.path.join(d, name + '.lib')
    with open(lib, 'w') as f: f.write('library(t) {\n cell(t) {%s }\n}\n' % body)
    with open(lib[:-4] + '_ref.txt', 'w') as f:
        f.write('QB_ETM_REF period 2.0 max_transition 0.5\n' + ''.join('%s x 0.001000\n' % p for p, *_ in pins))
    return lib

def groups(t, rx):   # [(group 1, start of header, index after the closing brace)] of the groups rx (ending in '{') matches
    out = []
    for m in re.finditer(rx, t):
        depth = 1
        for b in re.finditer(r'[{}]', t[m.end():]):
            depth += 1 if b.group(0) == '{' else -1
            if not depth: break
        out.append((m.group(1), m.start(), m.end() + b.end()))
    return out

with tempfile.TemporaryDirectory(prefix='etmcheck_test_') as d:
    CK = 'clk'
    for name, x, rc, must in [
            ('sync_setup_hold', [(CK, 'setup_rising'), (CK, 'hold_rising')], 0, [r'data_in 2, async_in 0', r'arcs +0 bad']),
            ('async_recovery_removal', [(CK, 'recovery_rising'), (CK, 'removal_rising')], 0, [r'data_in 1, async_in 1', r'arcs +0 bad']),
            ('no_check_arcs', [], 1, [r'x \(input\) no setup / hold nor recovery / removal arc from a clock pin']),
            ('recovery_only', [(CK, 'recovery_rising')], 1, [r'x \(input\) no setup / hold nor removal arc']),
            ('setup_and_removal', [(CK, 'setup_rising'), (CK, 'removal_rising')], 1, [r'x \(input\) no hold nor recovery arc']),
            ('recovery_removal_from_data_pin', [('d', 'recovery_rising'), ('d', 'removal_rising')], 1,
             [r'x \(input\) no setup / hold nor recovery / removal arc from a clock pin'])]:
        case('synthetic ' + name, synthetic(d, name, x), rc, must)
    if len(sys.argv) > 1:
        src = sys.argv[1]
        t = open(src).read(); ref = open(src[:-4] + '_ref.txt').read()
        pins = groups(t, r'\n\s*pin\s*\(\s*"?([^")]+)"?\s*\)\s*\{')
        def ttypes(b, e): return set(re.findall(r'timing_type\s*:\s*(\w+)', t[b:e]))
        def is_clock(b, e): return bool(re.search(r'^\s*clock\s*:\s*true\s*;', t[b:e], re.M))
        def direction(b, e): return re.search(r'^\s*direction\s*:\s*"?(\w+)', t[b:e], re.M).group(1)
        asyn = [(p, b, e) for p, b, e in pins if direction(b, e) == 'input' and ttypes(b, e)
                and all(re.match(r'(recovery|removal)_', x) for x in ttypes(b, e))]
        data = next(p for p, b, e in pins if direction(b, e) == 'input' and not is_clock(b, e) and (p, b, e) not in asyn)
        print('TEST real %s: asynchronous inputs (recovery / removal only) %s; a non-clock input %s' % (src, ' '.join(p for p, *_ in asyn) or 'none', data))
        if not asyn: print('TEST FAIL real: no asynchronous input in the file'); fails += 1
        case('real ' + os.path.basename(src), src, None, [r'async_in %d,' % len(asyn), r'ETMCHECK arcs +0 bad'])
        for p, b, e in asyn:
            for kind in ('no_timing_groups', 'related_' + re.sub(r'\W', '_', data)):
                body = t[b:e]
                if kind == 'no_timing_groups':
                    for _, gb, ge in reversed(groups(body, r'\btiming\s*\(\s*\)()\s*\{')): body = body[:gb] + body[ge:]
                else: body = re.sub(r'(related_pin\s*:\s*)"[^"]*"', lambda m: '%s"%s"' % (m.group(1), data), body)
                lib = os.path.join(d, 'real_%s_%s.lib' % (re.sub(r'\W', '_', p), kind))
                with open(lib, 'w') as f: f.write(t[:b] + body + t[e:])
                with open(lib[:-4] + '_ref.txt', 'w') as f: f.write(ref)
                case('real %s %s' % (p, kind), lib, 1, [re.escape(p) + r' \(input\) no setup / hold nor recovery / removal arc from a clock pin'])
print('TEST %s: %d failed' % ('FAIL' if fails else 'PASS', fails))
sys.exit(1 if fails else 0)
