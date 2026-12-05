#!/usr/bin/env python3
"""Isolate the effect of letting FLW be the integer-lane half of a pair (2nd FP regfile write port)."""
import os
HERE = os.path.dirname(os.path.abspath(__file__))
os.chdir(HERE)   # corpora (k/, obj/, acc/, tuned/) are addressed relative to this folder
BSG = os.environ.get('BSG_MANYCORE_DIR', os.path.join(HERE, '..', '..', '..'))   # bsg_manycore checkout
import glob, collections, importlib.util
spec=importlib.util.spec_from_file_location('timing',os.path.join(HERE,'timing.py')); T=importlib.util.module_from_spec(spec); spec.loader.exec_module(T)
spec=importlib.util.spec_from_file_location('oracle',os.path.join(HERE,'oracle.py')); O=importlib.util.module_from_spec(spec); spec.loader.exec_module(O)
p=T.p
def A(a,b):      return p.pol_A(a,b)
def A_flw(a,b):  return p.pol_A(a,b) or (a.k=='flw' and b.k=='fp' and not p.dep(a,b))
def B(a,b):      return p.pol_B(a,b)
def B_flw(a,b):  return p.pol_B(a,b) or (a.k=='flw' and b.k=='fp' and not p.dep(a,b)) or (a.k=='fp' and b.k=='flw' and not p.dep(a,b))
POL=[('int;fp',A),('int;fp +FLW',A_flw),('either order',B),('either +FLW',B_flw)]

# rescheduled variants: patch the oracle's pairing rule
def can_pair_factory(with_flw):
    def cp(mode,a,b):
        fa,fb=a.k=='fp',b.k=='fp'
        if fa==fb: return False
        other=b if fa else a
        return other.k in (('alu','load','store','branch','flw') if with_flw else ('alu','load','store','branch'))
    return cp

def loops_of(paths):
    out=[]
    for path in paths:
        for (pth,addr,body,res) in p.analyze(path):
            if any((i.m=='jal' and i.rd=='x1') or i.m in('jalr','ret','call') for i in body): continue
            out.append(body)
    return out

def report(title,paths):
    L=loops_of(paths); N=sum(len(b) for b in L)
    nflw=sum(1 for b in L for i in b if i.k=='flw'); nfp=sum(1 for b in L for i in b if i.k=='fp')
    base=sum(T.cycles_per_iter(b,None,0) for b in L)
    print(f'\n== {title}: {len(L)} loops, {N} instrs ({100*nflw/N:.0f}% FLW, {100*nfp/N:.0f}% pairable FP ops), {base/N:.2f} cycles/instr single issue')
    for name,pol in POL:
        sl=sum(sum(p.slots(b,pol,al) for al in range(4))/4 for b in L)
        cy=sum(sum(T.cycles_per_iter(b,pol,al) for al in range(4))/4 for b in L)
        print(f'   as compiled  {name:14s}: pairs use {100*(1-sl/N):4.1f}% of slots -> speedup {100*(base/cy-1):4.1f}%')
    for w in (False,True):
        O.can_pair=can_pair_factory(w)
        cy=sum(O.run(b,'IF') for b in L)
        print(f'   rescheduled  int+FP{" +FLW" if w else "     "}   : speedup {100*(base/cy-1):4.1f}%')
    cy=sum(O.run(b,'S') for b in L); print(f'   rescheduled  single issue  : speedup {100*(base/cy-1):4.1f}%')

report('repo saxpy listings (bsg_vanilla_2020 tune)', sorted(glob.glob(BSG+'/software/spmd/*/snippets/*.md')))
report('FP kernels, GCC13 -O2 -mtune=rocket', ['k/kernels.rocket.dis']+sorted(glob.glob('obj/*.rocket.dis')))
report('FP kernels, GCC13 -O2 -funroll-loops -mtune=rocket', ['k/kernels.rocket-funroll-loops.dis'])
report('FP kernels, GCC13 -O2 -mtune=sifive-7-series', ['k/kernels.sifive-7-series.dis']+sorted(glob.glob('obj/*.sifive-7-series.dis')))
report('FP kernels, GCC13 -O2 -funroll-loops -mtune=sifive-7-series', ['k/kernels.sifive-7-series-funroll-loops.dis'])
