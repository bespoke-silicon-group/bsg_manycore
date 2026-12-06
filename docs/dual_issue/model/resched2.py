#!/usr/bin/env python3
"""resched.py plus: (1) pointer bumps may move ahead of loads/stores that use the pointer
(the compiler adjusts the displacement), (2) per-loop view, (3) alignment sensitivity."""
import os
HERE = os.path.dirname(os.path.abspath(__file__))
os.chdir(HERE)   # corpora (k/, obj/, acc/, tuned/) are addressed relative to this folder
BSG = os.environ.get('BSG_MANYCORE_DIR', os.path.join(HERE, '..', '..', '..'))   # bsg_manycore checkout
import glob, sys, importlib.util
spec=importlib.util.spec_from_file_location('resched',os.path.join(HERE,'resched.py')); R=importlib.util.module_from_spec(spec); spec.loader.exec_module(R)
T=R.T; p=R.p

def view_off(body):
    vw=R.view(body,True)
    for d,v in enumerate(vw):
        i=body[d]
        if i.m=='addi' and i.rd and i.rd in i.srcs:            # self-increment
            for j in list(v.hard):
                if j<d and vw[j].k in R.MEM and d in vw[j].carried and vw[j].k not in R.STORES|{'x'}:
                    v.hard.discard(j)                          # load may follow the bump (offset adjusted)
                elif j<d and vw[j].k in R.STORES and d in vw[j].carried:
                    # only the base register may be the bumped one, not the stored value
                    v.hard.discard(j)
    return vw

def best(body, mode, aligns=(0,)):
    vw = view_off(body) if mode=='off' else R.view(body, mode=='ren')
    cands=[list(range(len(vw)))]
    for m in ('S','A','AL','AB','ABL','2W'):
        for by_orig in (False,True):
            for aa in (False,True):
                o=R.gen(vw,m,by_orig,aa)
                if o not in cands and R.legal(vw,o): cands.append(o)
    res={}; pick={}
    for name,pol in R.MACH:
        sc=[(sum(T.cycles_per_iter([vw[j] for j in o],pol,al) for al in aligns)/len(aligns),n) for n,o in enumerate(cands)]
        res[name],k=min(sc); pick[name]=[vw[j] for j in cands[k]]
    res['asis']=T.cycles_per_iter(vw,None,0)
    return res,pick

def report(title,paths):
    L=R.loops_of(paths); print(f'\n== {title} ({len(L)} loops)')
    for mode,aligns,lbl in (('keep',(0,),'registers kept, loops aligned   '),('off',(0,),'renamed + movable pointer bumps  '),('off',(0,1,2,3),'same, loops not aligned (avg)   ')):
        tot={}
        for b in L:
            for k,v in best(b,mode,aligns)[0].items(): tot[k]=tot.get(k,0)+v
        s=tot['single']
        print(f'  [{lbl}] resched alone {100*(tot["asis"]/s-1):4.1f}% | over rescheduled single: ' +
              '  '.join(f'{n} {100*(s/tot[n]-1):4.1f}%' for n,_ in R.MACH[1:]))
    return L

if __name__=='__main__':
    report('repo saxpy listings (bsg_vanilla_2020 tune)', sorted(glob.glob(BSG+'/software/spmd/*/snippets/*.md')))
    report('FP kernels, GCC13 -O2', ['k/kernels.rocket.dis']+sorted(glob.glob('obj/*.rocket.dis')))
    report('FP kernels, GCC13 -O2 -funroll-loops', ['k/kernels.rocket-funroll-loops.dis'])
    # one concrete loop: the 20-instruction unrolled saxpy that ships in the repo
    path=BSG+'/software/spmd/bsg_attr_noalias_remote_ex/snippets/saxpy_c.md'
    for (pth,addr,body,r) in p.analyze(path):
        for mode in ('keep','off'):
            res,pick=best(body,mode)
            print(f'\nrepo saxpy (noalias, unroll 4), {len(body)} instrs, mode={mode}: ' + '  '.join(f'{k}={v:.0f}' for k,v in res.items()))
        print('  order chosen for int;FP +FLW (mode=off):')
        for v in pick['int;FP +FLW']: print('     ',v.k.ljust(6),v.text)
