#!/usr/bin/env python3
"""Directed cases for the single-tile testbench.

148 small programs. Each runs a stream of "integer instruction, then FP instruction"
sequences (addi x10,x10,1; fadd.s f1,f1,f2) in a situation that random programs rarely reach:
  irq-72 .. irq-199   a remote interrupt arrives in each of 128 consecutive cycles of the
                      stream; exactly one is taken and mret returns to the recorded mepc
  trace-0 .. trace-3  the trace interrupt is enabled by a CSR instruction that waits for a
                      slow remote load; the stream starts at each place in an icache line
  stress-N            credit limit 1, heavy back-pressure, remote loads and stores, FDIV,
                      fflags, at response latency N
  dense-cold          empty icache with slow, bursty refills
  live-line           the host rewrites a line of code while the core runs; then it is executed
  freeze-N            the tile is frozen for 40 cycles from cycle N of the stream
  first-dram, first-dmem
                      the FP instruction of each pair waits for an FP load, and the integer
                      instruction in front of it is a load that the next instruction needs
                      (flw f8; lw x10; fadd.s f1,f1,f8; add x11,x11,x10), with the data in the
                      DRAM or in DMEM. The lw must not wait for the fadd.s: with dual issue
                      on, these two programs may not take more cycles than with it off
Every run must end cleanly (as in run.py) and leave the expected value in f1, and all
simulators given must leave the same final state. With --ref, that simulator must also print
exactly what this tree prints. With --on (this tree with dual issue on), pairs must have been
issued.

usage: cases.py [--sim SIM] [--ref SIM] [--on SIM] [--case TAG ...] [--jobs N]
Files are written to $BUILD/cases (default build/cases). The exit status is 1 on any finding.
"""
import argparse, os, re, sys
from multiprocessing import Pool
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import rv
from run import BUILD, run_sim, digest, printed, first_diff

def program(kind, offset=0):
    p = rv.Prog()
    p.jal(0, 'remote')
    p.jal(0, 'trace')
    # the two handlers: clear the pending bit, count in x31 (remote) or x29 (trace)
    p.label('remote'); p.li(30, 0x10000); p.csr(3, 0, rv.CSR_MIP, 30); p.addi(31, 31, 1); p.mret()
    p.label('trace');  p.li(30, 0x20000); p.csr(3, 0, rv.CSR_MIP, 30); p.addi(29, 29, 1); p.mret()
    p.label('start')
    start = len(p.items)
    for x in range(1, 32): p.addi(x, 0, 0)
    p.li(2, rv.DMEM_BASE); p.li(3, rv.DRAM_BASE); p.li(4, rv.HOST); p.li(24, 0x3f800000)
    for f in range(32): p.fmv_w_x(f, 24)      # every FP register is 1.0
    p.li(20, 1); p.csr(1, 0, rv.CSR_CREDIT, 20)
    def align(off=0):
        while len(p.items) % 4 != off: p.emit(rv.NOP)
    def pair():
        p.addi(10, 10, 1)
        p.emit(rv.R(rv.OPFP, 0, 0, 1, 1, 2))   # fadd.s f1, f1, f2
    if kind == 'trace':
        p.csr(6, 0, rv.CSR_MSTATUS, 8)
        for k in range(8):
            p.lw(18, 0, 3)                     # the trace mask, from the DRAM
            p.csr(2, 0, rv.CSR_MIE, 18)
            align(offset); pair(); pair()
            p.csr(1, 0, rv.CSR_MIE, 0); p.csr(1, 0, rv.CSR_MIP, 0)
    elif kind == 'live':
        p.label('wait'); p.lw(11, 0, 2); p.br(0, 11, 0, 'wait'); p.jal(0, 'changed')
        p.label('back'); p.jal(0, 'dump')
        align()
        p.label('changed'); p.emit(rv.NOP); p.emit(rv.NOP); p.emit(rv.NOP); p.jal(0, 'back')
    elif kind in ('first-dram', 'first-dmem'):
        base = 3 if kind == 'first-dram' else 2
        p.li(20, 4); p.csr(1, 0, rv.CSR_CREDIT, 20)      # several loads can be on their way
        align()
        for k in range(64):
            p.emit(rv.I(rv.LOADFP, 2, 8, base, 4 * (k % 16)))        # flw f8
            p.lw(10, 64 + 4 * (k % 16), base)                        # lw x10: pairs with the fadd.s
            p.emit(rv.R(rv.OPFP, 0, 0, 1, 1, 8))                     # fadd.s f1, f1, f8
            p.emit(rv.R(rv.OP, 0, 0, 11, 11, 10))                    # add x11, x11, x10
    else:
        if kind == 'irq':
            p.li(20, 0x10000); p.csr(1, 0, rv.CSR_MIE, 20); p.csr(6, 0, rv.CSR_MSTATUS, 8)
        if kind == 'stress':
            p.li(24, 0); p.fmv_w_x(3, 24); p.emit(rv.R(rv.OPFP, 0, 0x0c, 4, 2, 3))   # fdiv.s f4, f2, f3
            for f in range(8, 16):
                p.emit(rv.I(rv.LOADFP, 2, f, 3, (f - 8) * 4)); p.lw(f, (f - 8) * 4, 3)
        align(offset)
        for k in range(64):
            if kind == 'stress' and k % 4 == 0: p.sw(10, 64 + (k % 8) * 4, 3)
            pair()
        p.csr(2, 19, rv.CSR_FFLAGS, 0)
    # dump the state to the host and finish
    p.label('dump'); p.csr(7, 0, rv.CSR_MSTATUS, 8); p.emit(0x0000000f)
    for x in [10, 11, 19]: p.host_store(x, 0x100 + x, 25)
    for f in [1, 4, 8, 9, 10, 11, 12, 13, 14, 15]: p.fmv_x_w(24, f); p.host_store(24, 0x140 + f, 25)
    p.csr(2, 24, rv.CSR_FCSR, 0); p.host_store(24, 0x160, 25)
    p.host_store(29, 0x1f0, 25); p.host_store(31, 0x1f1, 25); p.finish()
    p.label('__halt'); p.jal(0, '__halt')
    return p, start

def specifications():
    """(kind, tag, timing plusargs, line offset of the stream, host events)"""
    for t in range(72, 200):
        yield 'irq', 'irq-%d' % t, ['+lat=4'], 0, [(t, 0, 0x3fff, 1)]
    for offset in range(4):
        yield 'trace', 'trace-%d' % offset, ['+lat=80', '+jitter=30', '+reorder', '+seed=91'], offset, []
    for lat in [0, 1, 3, 15, 60, 120]:
        yield 'stress', 'stress-%d' % lat, ['+lat=%d' % lat, '+jitter=10', '+burst=8', '+bp_fwd=80', '+reorder', '+seed=713'], 0, []
    yield 'dense', 'dense-cold', ['+icache_words=0', '+lat=50', '+jitter=30', '+burst=4', '+bp_fwd=60', '+reorder', '+seed=217'], 0, []
    yield 'live', 'live-line', ['+lat=3'], 0, []
    for t in [85, 90, 95, 100, 105, 110]:
        yield 'dense', 'freeze-%d' % t, ['+lat=4'], 0, [(t, 0, 0x8000, 1), (t + 40, 0, 0x8000, 0)]
    yield 'first-dram', 'first-dram', ['+lat=30'], 0, []
    yield 'first-dmem', 'first-dmem', ['+lat=4'], 0, []

# f1 at the end: 1.0 plus one for every fadd.s of the stream
EXPECTED_F1 = {'live': '40000000', 'trace': '41880000'}   # 2.0, 17.0; all others 65.0
def expected_f1(kind): return EXPECTED_F1.get(kind, '42820000')

def generate(root):
    cases = []
    for kind, tag, timing, offset, events in specifications():
        d = os.path.join(root, tag)
        os.makedirs(d, exist_ok=True)
        p, start = program(kind, offset)
        p.write_hex(d + '/prog.hex')
        # (x2 points to DMEM word 512; the FP loads of first-dmem add 1.0 each, as those from the DRAM do)
        rv.write_words(d + '/dmem.hex', [0] * 512 + [0x3f800000 if kind == 'first-dmem' else 0] * 512)
        rv.write_words(d + '/dram.hex', [0x20000 if kind == 'trace' else 0x3f800000] * 128)
        if kind == 'live':
            at = p.labels['changed']
            words = [rv.I(rv.OPI, 0, 10, 10, 1), rv.R(rv.OPFP, 0, 0, 1, 1, 2), rv.NOP, rv.J(0, 4 * (p.labels['back'] - at - 3))]
            # the host replaces all four words in order, then tells the program through DMEM
            events = [(120 + i * 4, 0, (1 << 22) + at + i, w) for i, w in enumerate(words)]
            events.append((150, 0, 512, 1))
        args = ['+prog=%s/prog.hex' % d, '+dmem=%s/dmem.hex' % d, '+dram=%s/dram.hex' % d,
                '+dram_base=81000800', '+pc_init=%d' % start] + timing
        if events:
            with open(d + '/events.txt', 'w') as f:
                f.write(''.join('%d %d %x %x\n' % e for e in events))
            args.append('+events=%s/events.txt' % d)
        cases.append((tag, kind, d, args))
    return cases

def one(job):
    (tag, kind, d, args), sims = job
    res = []
    outs = {s: run_sim(p, args, max_cycles=20000) for s, p in sims}
    dg = {s: digest(outs[s]) for s, _ in sims}
    for s, _ in sims:
        x = dg[s]; out = outs[s] or ''
        if x['bad'] or x['finish'] is None: res.append((s, 'bad: %s' % [b[:100] for b in x['bad'][:3]]))
        want = '[HOST] epa=0000141 data=' + expected_f1(kind)
        if x['host'].count(want) != 1: res.append((s, 'f1 at the end is not ' + expected_f1(kind)))
        if kind == 'irq':
            irq = re.findall(r'^\[IRQ\] c=\d+ mepc<=(\w+)$', out, re.M)
            ret = re.findall(r'^\[MRET\] c=\d+ to (\w+)$', out, re.M)
            if len(irq) != 1 or irq != ret or x['irq'].get('00001f1') != '00000001':
                res.append((s, 'not one interrupt with a matching mret: mepc %s, mret to %s' % (irq, ret)))
        if x['host'] != dg['new']['host']: res.append((s, 'final state: ' + first_diff(dg['new']['host'], x['host'])))
        # a pair must not be slower than its two instructions one after the other
        if kind.startswith('first') and x['finish'] is not None and dg['new']['finish'] is not None and x['finish'] > dg['new']['finish']:
            res.append((s, 'takes %d cycles, more than the %d of this tree with dual issue off' % (x['finish'], dg['new']['finish'])))
    if 'ref' in dg:
        a, b = printed(outs['new']), printed(outs['ref'])
        if a != b: res.append(('ref', 'does not print what this tree prints: ' + first_diff(a, b)))
    if res:
        for s, _ in sims:
            with open('%s/%s.log' % (d, s), 'w') as f: f.write(outs[s] or '')
    pairs = dg['on']['dualcov'][0] if 'on' in dg and dg['on']['dualcov'] else 0
    return tag, res, {s: dg[s]['finish'] for s, _ in sims}, pairs

if __name__ == '__main__':
    ap = argparse.ArgumentParser(usage=__doc__)
    ap.add_argument('--sim', default=os.path.join(BUILD, 'new', 'sim'))
    ap.add_argument('--ref')
    ap.add_argument('--on')
    ap.add_argument('--case', action='append')
    ap.add_argument('--jobs', type=int, default=int(os.environ.get('JOBS', 8)))
    a = ap.parse_args()
    sims = [('new', os.path.abspath(a.sim))]
    if a.ref: sims.append(('ref', os.path.abspath(a.ref)))
    if a.on: sims.append(('on', os.path.abspath(a.on)))
    cases = generate(os.path.join(BUILD, 'cases'))
    if a.case:
        unknown = set(a.case) - {c[0] for c in cases}
        if unknown: sys.exit('unknown cases: ' + ' '.join(sorted(unknown)))
        cases = [c for c in cases if c[0] in a.case]
    nfail = 0; cyc = {}; pairs = 0
    with Pool(a.jobs) as pool:
        for tag, res, fin, np in pool.imap(one, [(c, sims) for c in cases]):
            pairs += np
            for s, c in fin.items(): cyc[s] = cyc.get(s, 0) + (c or 0)
            if res:
                nfail += 1
                print('%s: %d findings (logs in %s/cases/%s)' % (tag, len(res), BUILD, tag))
                for s, what in res[:6]: print('   %-4s %s' % (s, what[:230]))
    print('%d cases: %d with findings' % (len(cases), nfail))
    print('cycles: ' + '  '.join('%s %d' % (s, cyc.get(s, 0)) for s, _ in sims))
    if a.on:
        print('pairs issued: %d' % pairs)
        if pairs == 0: sys.exit(1)
    sys.exit(1 if nfail else 0)
