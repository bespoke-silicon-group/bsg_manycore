#!/usr/bin/env python3
"""Do the results depend on uninitialized state? (Verilator only)

Verilator gives every variable without an initial value 0 by default, and a random value with
+verilator+rand+reset+2 (seed: +verilator+seed+N). A four-state simulator starts them at X.
A result that changes with the random values is one that Verilator and a four-state simulator
need not agree on.

For the programs and timing conditions of run.py, each simulator given runs from zeros and
from three random initializations. All it prints (cycle numbers, traces, counters) must be
the same.

Random values are harsher than X before the reset has gone through the tile: basejump's
checks see impossible FIFO states and packets in the first clock cycle, where X would keep
them quiet. Those messages (time stamps up to PRE_RESET) are set aside and the runs are
allowed to go on; any later error is a difference.

usage: xinit.py <first_seed> <count> [--mode MODE ...] [--sim SIM] [--ref SIM] [--on SIM ...] [--jobs N]
The exit status is 1 if any program differs.
"""
import argparse, os, re, shutil, subprocess, sys
from multiprocessing import Pool
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from run import BUILD, MAXC, variants, program

INITS = [[], ['+verilator+rand+reset+2', '+verilator+seed+1'], ['+verilator+rand+reset+2', '+verilator+seed+2'],
         ['+verilator+rand+reset+2', '+verilator+seed+77']]
PRE_RESET = 50   # time units; the testbench holds reset for 200
ERR = re.compile(r'^\[(\d+)\] %(Error|Warning)')

def out(sim, args):
    r = subprocess.run([sim] + args + ['+max_cycles=%d' % MAXC, '+trace', '+verbose', '+cov', '+verilator+error+limit+1000000'],
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=900)
    lines = []; early = 0
    for l in r.stdout.splitlines():
        if l.startswith('- '): continue
        m = ERR.match(l)
        if m and int(m.group(1)) <= PRE_RESET: early += 1; continue
        if l.startswith('-Info:') and 'Verilog $stop, ignored' in l: continue
        lines.append(l)
    return r.returncode, lines, early

def one(job):
    mode, seed, sims = job
    d, g = program(mode, seed, sub='xinit')
    res = []; n = 0; early = 0; kinds = {}
    for name, args in variants(mode, seed, d, g):
        for s, sim in sims:
            ref = out(sim, args)
            if ref[0] or ref[2]: res.append((name, s, 'run from zeros: exit %d, %d early messages' % (ref[0], ref[2])))
            if not any(l.startswith('[FINISH]') for l in ref[1]): res.append((name, s, 'no finish'))
            for init in INITS[1:]:
                o = out(sim, args + init)
                n += 1
                early += o[2]
                if o[:2] != ref[:2]:
                    k = next((i for i, (a, b) in enumerate(zip(ref[1], o[1])) if a != b), min(len(ref[1]), len(o[1])))
                    a = ref[1][k] if k < len(ref[1]) else '<end>'
                    b = o[1][k] if k < len(o[1]) else '<end>'
                    res.append((name, s, '%s: line %d: %s | %s' % (init[1], k, a[:90], b[:90])))
                    # which kinds of line differ (the tag in front), over the whole output
                    if len(o[1]) != len(ref[1]) or o[0] != ref[0]: kinds['<length or exit status>'] = kinds.get('<length or exit status>', 0) + 1
                    else:
                        for a, b in zip(ref[1], o[1]):
                            if a != b:
                                t = a.split()[0] if a.split() else '<empty>'
                                kinds[t] = kinds.get(t, 0) + 1
    if not res: shutil.rmtree(d)
    return mode, seed, n, res, early, kinds

if __name__ == '__main__':
    ap = argparse.ArgumentParser(usage=__doc__)
    ap.add_argument('first', type=int)
    ap.add_argument('count', type=int)
    ap.add_argument('--mode', action='append', choices=['plain', 'int', 'far', 'irq', 'nest'])
    ap.add_argument('--sim', default=os.path.join(BUILD, 'new', 'sim'))
    ap.add_argument('--ref')
    ap.add_argument('--on', action='append', default=[])
    ap.add_argument('--jobs', type=int, default=int(os.environ.get('JOBS', 8)))
    a = ap.parse_args()
    sims = [('new', os.path.abspath(a.sim))]
    if a.ref: sims.append(('ref', os.path.abspath(a.ref)))
    sims += [('on%d' % (i + 1), os.path.abspath(p)) for i, p in enumerate(a.on)]
    modes = a.mode or ['plain', 'irq', 'nest', 'far', 'int']
    jobs = [(m, s, sims) for m in modes for s in range(a.first, a.first + a.count)]
    total = bad = early = 0; kinds = {}
    with Pool(a.jobs) as pool:
        for mode, seed, n, res, e, kk in pool.imap_unordered(one, jobs):
            total += n; early += e
            for t, c in kk.items(): kinds[t] = kinds.get(t, 0) + c
            if res:
                bad += 1
                print('%s %d: %d differences' % (mode, seed, len(res)))
                for name, s, what in res[:6]:
                    print('   %-9s %-4s %s' % (name, s, what[:230]))
                sys.stdout.flush()
    if kinds: print('lines that differ, by tag: ' + '  '.join('%s %d' % kv for kv in sorted(kinds.items())))
    print('%d programs, %d runs with random initial values compared with the run from zeros: %d programs with differences'
          % (len(jobs), total, bad))
    print('%d assertion messages before the reset took effect were set aside' % early)
    sys.exit(1 if bad else 0)
