#!/usr/bin/env python3
"""Random programs on one tile, each under many timing conditions.

A random program (rv.py) runs on this tree's simulator under 5 to 18 timing conditions of the
testbench: response latency, jitter, reordering, bursts, back-pressure, a cold icache, host
traffic (including loads of the icache), interrupts. For every program:
  1. every run ends without an error, a failed assertion or a timeout, with credits and
     scoreboards clean;
  2. the final state (registers, FP registers, fcsr, memory windows) is the same under every
     timing condition;
  3. with --ref, another simulator prints what this tree's prints, every trace line with
     its cycle number. The other simulator is the RTL of another revision (for a change that
     must not alter behaviour) or this RTL built with another tool (VCS against Verilator).

usage: run.py <mode> <first_seed> <count> [--sim SIM] [--ref SIM] [--pairs W] [--jobs N] [--keep]
  mode plain : integer and FP code, no interrupts
       int   : integer code; FP only in the set-up, the final dump and where a jump lands
               in the FP instruction behind an integer one
       far   : like plain, with a function above 4 KB (icache conflicts) and cold icache variants
       irq   : interrupt-safe code; variants add trace single-stepping and remote interrupts
       nest  : nested interrupts
  --pairs W  : weight of "integer instruction, then FP instruction" sequences in the mix
Programs are written to $BUILD/runs (default build/runs) and removed unless they have findings.
The exit status is 1 if any program has findings.
"""
import argparse, os, random, re, shutil, subprocess, sys
from multiprocessing import Pool
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import rv

BUILD = os.environ.get('BUILD', os.path.join(HERE, 'build'))
MAXC = 400000
ICACHE_EPA = 1 << 22  # word EPA of the icache: PC 0
ICACHE_ENTRIES = 1024
ICACHE_WINDOW = 0x2000  # word EPA of the icache window: the word in slot 0; + ICACHE_ENTRIES: its PC
# the interrupt counters that the handlers keep: they depend on when interrupts arrive
IRQ_EPAS = ('00001f0', '00001f1')
CLEAN = '[INV] remote_req_counter=3 out_credits_used=0 aq=0 int_sb=00000000 float_sb=00000000'

def variants(mode, seed, d, g):
    """The timing conditions for one program: (name, plusargs)."""
    r = random.Random(seed * 7919 + 1)
    S = '+seed=%d' % r.randrange(1, 1 << 30)
    base = ['+prog=%s/prog.hex' % d, '+dram=%s/dram.hex' % d, '+dram_base=81000700']
    dm = '+dmem=%s/dmem.hex' % d
    v = []
    if mode in ('plain', 'int', 'far'):
        ev = '%s/ev.txt' % d
        ri = random.Random(seed * 7919 + 2)
        nwords = len(g.p.items)
        with open(ev, 'w') as f:
            t = 0
            for _ in range(400):
                t += r.randrange(1, 12)
                if r.random() < 0.5: f.write('%d 1 %x 0\n' % (t, r.randrange(0, 1024)))
                else: f.write('%d 0 %x %x\n' % (t, r.randrange(0, 400), r.getrandbits(32)))
                # icache loads of the program's PCs, or of their slots through the window,
                # sometimes back to back
                for _ in range(ri.choice([0, 0, 1, 1, 2, 3])):
                    pc = ri.randrange(0, nwords)
                    slot = pc % ICACHE_ENTRIES
                    a = ri.choice([ICACHE_EPA + pc, ICACHE_WINDOW + slot, ICACHE_WINDOW + ICACHE_ENTRIES + slot])
                    f.write('%d 1 %x 0\n' % (t, a))
        v = [('ref',      [dm, '+lat=4']),
             ('lat0',     [dm, '+lat=0']),
             ('lat1',     [dm, '+lat=1']),
             ('jit',      [dm, '+lat=3', '+jitter=4', S]),
             ('lat20',    [dm, '+lat=20']),
             ('bp',       [dm, '+lat=0', '+bp_fwd=50', S]),
             ('reorder',  [dm, '+lat=2', '+jitter=10', '+reorder', S]),
             ('burst',    [dm, '+lat=1', '+burst=3', S]),
             ('mix',      [dm, '+lat=0', '+jitter=3', '+burst=4', '+reorder', '+bp_fwd=30', S]),
             ('miss',     [dm, '+lat=4', '+icache_words=%d' % (4 * r.randrange(0, 60)), '+jitter=2', S]),
             ('cold',     [dm, '+lat=0', '+icache_words=0', '+reorder', '+jitter=6', '+burst=2', S]),
             ('hostio',   [dm, '+lat=2', '+jitter=3', '+events=' + ev, '+bp_rev=30', '+readback', S]),
             ('hostmix',  [dm, '+lat=0', '+burst=3', '+reorder', '+events=' + ev, '+icache_words=%d' % (4 * r.randrange(0, 60)), '+readback', S]),
             ('icwin',    [dm, '+lat=1', '+jitter=3', '+events=' + ev, '+icwin', '+readback', S]),
             ('slow',     [dm, '+lat=60', '+jitter=40', '+reorder', S]),
             ('bp90',     [dm, '+lat=1', '+bp_fwd=90', S]),
             ('burst8',   [dm, '+lat=0', '+burst=8', '+reorder', '+jitter=20', S]),
             ('coldbp',   [dm, '+icache_words=0', '+bp_fwd=70', '+lat=3', '+jitter=9', '+burst=3', S])]
    elif mode == 'nest':
        pc = '+pc_init=%d' % g.start_word
        def dmem_with(w0):
            fn = '%s/dmem_%x.hex' % (d, w0)
            rv.write_words(fn, [w0] + g.dmem[1:])
            return '+dmem=' + fn
        def irq_events(tag, lo, hi):
            fn = '%s/ev_%s.txt' % (d, tag)
            with open(fn, 'w') as f:
                t = 150
                for _ in range(2000):
                    t += r.randrange(lo, hi)
                    f.write('%d 0 3fff 1\n' % t)
            return '+events=' + fn
        v = [('ref',   [dmem_with(0), pc, '+lat=4']),
             ('n1',    [dmem_with(0x10000), pc, '+lat=2', irq_events('a', 1, 120), S]),
             ('n2',    [dmem_with(0x10000), pc, '+lat=0', '+jitter=3', irq_events('b', 1, 70), S]),
             ('n3',    [dmem_with(0x10000), pc, '+lat=1', '+jitter=8', '+reorder', '+burst=3', '+bp_fwd=40', '+icache_words=%d' % (4 * r.randrange(0, 60)), irq_events('c', 1, 90), S]),
             ('n4',    [dmem_with(0x10000), pc, '+lat=3', irq_events('d', 20, 45), S])]
    elif mode == 'irq':
        pc = '+pc_init=%d' % g.start_word
        def dmem_with(w0):
            fn = '%s/dmem_%x.hex' % (d, w0)
            rv.write_words(fn, [w0] + g.dmem[1:])
            return '+dmem=' + fn
        def irq_events(tag, gap):
            fn = '%s/ev_%s.txt' % (d, tag)
            with open(fn, 'w') as f:
                t = 150
                for _ in range(3000):
                    t += r.randrange(1, gap)
                    f.write('%d 0 3fff 1\n' % t)
            return '+events=' + fn
        v = [('ref',       [dmem_with(0), pc, '+lat=4']),
             ('trace',     [dmem_with(0x20000), pc, '+lat=4']),
             ('trace0',    [dmem_with(0x20000), pc, '+lat=0', '+jitter=2', S]),
             ('tracemix',  [dmem_with(0x20000), pc, '+lat=1', '+jitter=6', '+reorder', '+burst=2', '+bp_fwd=30', '+icache_words=%d' % (4 * r.randrange(0, 60)), S]),
             ('remote',    [dmem_with(0x10000), pc, '+lat=2', irq_events('a', 40), S]),
             ('remote0',   [dmem_with(0x10000), pc, '+lat=0', '+jitter=3', irq_events('b', 9), S]),
             ('remotemix', [dmem_with(0x10000), pc, '+lat=1', '+jitter=8', '+reorder', '+burst=3', '+bp_fwd=40', '+icache_words=%d' % (4 * r.randrange(0, 60)), irq_events('c', 25), S]),
             ('both',      [dmem_with(0x30000), pc, '+lat=2', '+jitter=5', '+reorder', irq_events('d', 30), S]),
             ('masked',    [dmem_with(0), pc, '+lat=2', irq_events('e', 20), S])]
    return [(n, base + a) for n, a in v]

def program(mode, seed, pairs=6, sub='runs'):
    """Generate the program of a mode and seed in its run directory: (directory, generator)."""
    d = '%s/%s/%s_%d' % (BUILD, sub, mode, seed)
    os.makedirs(d, exist_ok=True)
    prof = {'plain': 'fp', 'int': 'int', 'irq': 'irq', 'far': 'fp', 'nest': 'irq'}[mode]
    irq = mode in ('irq', 'nest')
    g = rv.generate(seed, d, prof, nsnip=random.Random(seed).choice([60, 120, 200]), far=(mode == 'far'),
                    vectors=irq, nest=(mode == 'nest'), pairs=pairs)
    return d, g

def run_sim(sim, args, max_cycles=MAXC):
    """The simulator's output. stderr goes with stdout, and a simulator that does not exit
    with 0 has failed, whatever it printed."""
    try:
        r = subprocess.run([sim] + args + ['+max_cycles=%d' % max_cycles, '+trace', '+verbose', '+cov'],
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=900)
    except subprocess.TimeoutExpired:
        return None
    out = r.stdout
    if r.returncode:
        out += '\n[SIM_ERROR] exit=%d\n' % r.returncode
    return out

def digest(out):
    """What a run left behind: the final state the program dumped to the host, the interrupt
    counters, the finish cycle, and everything that makes the run bad."""
    d = {'host': [], 'irq': {}, 'bad': [], 'finish': None}
    if out is None:
        d['bad'].append('[WALLTIMEOUT]')
        return d
    for l in out.splitlines():
        if l.startswith('[HOST]'):
            f = l.split()
            epa = f[1][len('epa='):] if len(f) > 2 else ''
            if epa in IRQ_EPAS: d['irq'][epa] = f[2][len('data='):]
            else: d['host'].append(l)
        elif l.startswith('[FINISH]'):
            d['finish'] = int(l.split('c=')[1])
        elif (l.startswith('[TIMEOUT]') or l.startswith('[FAILCALL]') or 'rror' in l or 'ERROR' in l or 'atal' in l
              or '[XFAIL]' in l or 'underflow' in l or 'overflow' in l):
            d['bad'].append(l)
    if not any('epa=0003ab4' in l for l in d['host']): d['bad'].append('[NOFINISH]')
    elif CLEAN not in out:
        d['bad'].append('[INV] ' + ' '.join(l for l in out.splitlines() if l.startswith('[INV]')))
    return d

CYCLE = re.compile(r' c=(-?\d+)')
def printed(out):
    """What a run printed, for the comparison with a reference: the testbench's lines in the
    order of their cycle numbers. The lines of one cycle are sorted, because two simulators
    may print them in either order. Left out: the simulator's own lines, the [INFO] lines of
    the RTL (their time format differs between simulators), the X checks of a VCS build."""
    rows = []
    for l in (out or '').splitlines():
        if not l.startswith('[') or l.startswith(('[INFO]', '[XCHECK]')): continue
        m = CYCLE.search(l)
        rows.append((int(m.group(1)) if m else 1 << 62, l))
    return [l for _, l in sorted(rows)]

def first_diff(a, b):
    for i, (x, y) in enumerate(zip(a, b)):
        if x != y: return 'item %d: %s | %s' % (i, x, y)
    return 'length %d vs %d' % (len(a), len(b))

def one(job):
    mode, seed, sims, keep, pairs = job
    d, g = program(mode, seed, pairs)
    res = []
    cyc = {}
    ref_host = None
    for name, args in variants(mode, seed, d, g):
        outs = {s: run_sim(p, args) for s, p in sims}
        dg = {s: digest(outs[s]) for s, _ in sims}
        if ref_host is None: ref_host = dg['new']['host']
        for s, _ in sims:
            x = dg[s]
            if x['bad']: res.append((name, s, 'bad: %s' % [b[:100] for b in x['bad'][:3]]))
            if x['host'] != ref_host: res.append((name, s, 'final state: ' + first_diff(ref_host, x['host'])))
            if x['finish'] is not None: cyc[s] = cyc.get(s, 0) + x['finish']
        if 'ref' in dg:
            a, b = printed(outs['new']), printed(outs['ref'])
            if a != b: res.append((name, 'ref', 'does not print what this tree prints: ' + first_diff(a, b)))
    if not res and not keep: shutil.rmtree(d)
    return seed, len(g.p.items), res, cyc

if __name__ == '__main__':
    ap = argparse.ArgumentParser(usage=__doc__)
    ap.add_argument('mode', choices=['plain', 'int', 'far', 'irq', 'nest'])
    ap.add_argument('first', type=int)
    ap.add_argument('count', type=int)
    ap.add_argument('--sim', default=os.path.join(BUILD, 'new', 'sim'))
    ap.add_argument('--ref')
    ap.add_argument('--pairs', type=int, default=6)
    ap.add_argument('--jobs', type=int, default=int(os.environ.get('JOBS', 8)))
    ap.add_argument('--keep', action='store_true')
    a = ap.parse_args()
    sims = [('new', os.path.abspath(a.sim))]
    if a.ref: sims.append(('ref', os.path.abspath(a.ref)))
    nfail = 0; cyc = {}
    with Pool(a.jobs) as pool:
        jobs = [(a.mode, s, sims, a.keep, a.pairs) for s in range(a.first, a.first + a.count)]
        for seed, n, res, cy in pool.imap_unordered(one, jobs):
            for k, v in cy.items(): cyc[k] = cyc.get(k, 0) + v
            if res:
                nfail += 1
                print('SEED %d (%d words): %d findings' % (seed, n, len(res)))
                for name, s, what in res[:8]:
                    print('   %-9s %-4s %s' % (name, s, what[:230]))
                sys.stdout.flush()
    print('mode %s pairs %d seeds %d..%d: %d programs with findings' % (a.mode, a.pairs, a.first, a.first + a.count - 1, nfail))
    print('cycles: ' + '  '.join('%s %d' % (s, cyc.get(s, 0)) for s, _ in sims))
    sys.exit(1 if nfail else 0)
