#!/usr/bin/env python3
"""
Which further relaxation is worth the most, on top of int;FP + FLW pairing?
Corpus: kernels built the way the retuned flow would build them (unrolled, 3 accumulators).
Every machine gets its own best schedule (greedy candidates, evaluated with the hardware
pairing rule: adjacent, same 4-word line, loop heads aligned, pair issues as a unit).
"""
import os
HERE = os.path.dirname(os.path.abspath(__file__))
os.chdir(HERE)   # corpora (k/, obj/, acc/, tuned/) are addressed relative to this folder
BSG = os.environ.get('BSG_MANYCORE_DIR', os.path.join(HERE, '..', '..', '..'))   # bsg_manycore checkout
import glob, sys, importlib.util
spec=importlib.util.spec_from_file_location('resched2',os.path.join(HERE,'resched2.py')); Q=importlib.util.module_from_spec(spec); spec.loader.exec_module(Q)
R=Q.R; T=R.T; p=R.p
CTL=R.CTL
base_lat=T.lat
LATCFG={'fp_fsw':4,'flw_fp':3,'fp_fp':3}
def lat(prod,cons,reg):
    if reg[0]=='f' and prod.k!='fdiv':
        if cons.k=='fsw': return LATCFG['fp_fsw'] if prod.k!='flw' else LATCFG['fp_fsw']
        if prod.k=='flw': return LATCFG['flw_fp']
        return LATCFG['fp_fp']
    return base_lat(prod,cons,reg)
T.lat=lat; R.lat=lat

INTH={'alu','load','store','flw'}
def alu1(i): return i.k=='alu' and len(i.srcs)<=1
def m0(a,b):       return a.k in INTH and b.k=='fp' and not p.dep(a,b)
def fsw_nf(a,b):   return a.k=='fsw' and b.k=='fp' and b.m not in p.FMA3
def fsw_any(a,b):  return a.k=='fsw' and b.k=='fp'
def fp_first(a,b): return a.k=='fp' and b.k in INTH|{'branch'} and not p.dep(a,b)
def bump_mem(a,b): return ((alu1(a) and b.k in ('flw','fsw')) or (a.k in ('flw','fsw') and alu1(b))) and not p.dep(a,b)
def alu_br(a,b):   return a.k=='alu' and b.k=='branch' and not p.dep(a,b)
def mem_br(a,b):   return a.k in ('flw','fsw') and b.k=='branch'
def two_ld(a,b):   return a.k in ('flw','load') and b.k in ('flw','load') and 'flw' in (a.k,b.k) and not p.dep(a,b)
def OR(*fs): return lambda a,b: any(f(a,b) for f in fs)
MACH={
 'single issue':                    None,
 'M0 = int;FP + FLW':               m0,
 'M0 + FSW rides (non-FMA partner)':OR(m0,fsw_nf),
 'M0 + FSW rides (any FP op)':      OR(m0,fsw_any),
 'M0 + FP-then-int order':          OR(m0,fp_first),
 'M0 + ALU;branch':                 OR(m0,alu_br),
 'M0 + bump with FLW/FSW':          OR(m0,bump_mem),
 'M0 + two loads per cycle':        OR(m0,two_ld),
 'any 2-wide':                      p.pol_E,
}

def gen(vw, pol, by_orig, aa, iters=10):
    N=len(vw); h=R.prio(vw); last={}; t=0; order=[]
    key=(lambda j:(-j,)) if by_orig else (lambda j:(h[j],-j))
    def ready(v):
        r=0
        for s in v.srcs:
            if s in last: tp,pi=last[s]; r=max(r,tp+lat(pi,v,s))
        return r
    for it in range(iters):
        done=set(); emitted=[]; off=0
        while len(done)<N:
            avail=[j for j in range(N) if j not in done and vw[j].hard<=done and vw[j].order<=done]
            rdy=[j for j in avail if ready(vw[j])<=t]
            if not rdy: t=min(ready(vw[j]) for j in avail); continue
            a=max(rdy,key=key); picks=[a]
            if pol is not None and not (aa and off==3) and vw[a].k not in CTL:
                c=[]
                for j in range(N):
                    if j in done or j==a or not vw[j].hard<=done or not vw[j].order<=(done|{a}) or ready(vw[j])>t: continue
                    if vw[j].k in CTL:
                        if pol(vw[a],vw[j]): c.append(j)
                    elif pol(vw[a],vw[j]) or pol(vw[j],vw[a]): c.append(j)
                if c:
                    b=max(c,key=key); picks=[a,b] if pol(vw[a],vw[b]) else [b,a]
            for j in picks:
                if vw[j].rd: last[vw[j].rd]=(t,vw[j])
                done.add(j); emitted.append(j)
            off=(off+len(picks))%4; t+=1
        order=emitted
    return order

def evaluate(L, names, mode='off'):
    tot={n:0.0 for n in names}; per=[]
    for b in L:
        vw = Q.view_off(b) if mode=='off' else R.view(b, mode=='ren')
        cache={}
        def cands(pol):
            k=id(pol)
            if k not in cache:
                cs=[]
                for by_orig in (False,True):
                    for aa in (False,True):
                        o=gen(vw,pol,by_orig,aa)
                        if R.legal(vw,o) and o not in cs: cs.append(o)
                cache[k]=cs
            return cache[k]
        row={}
        for n in names:
            pol=MACH[n]; C=[list(range(len(vw)))]+cands(None)+cands(p.pol_E)+(cands(pol) if pol not in (None,p.pol_E) else [])
            row[n]=min(T.cycles_per_iter([vw[j] for j in o],pol,0,40,20) for o in C)
            tot[n]+=row[n]
        per.append((b,row))
    return tot,per

if __name__=='__main__':
    which=sys.argv[1]
    L=R.loops_of(sorted(glob.glob('tuned/*.dis'))) if which=='tuned' else R.loops_of([a for a in sys.argv[2:]])
    names=list(MACH)
    tot,per=evaluate(L,names)
    s=tot['single issue']; m=tot['M0 = int;FP + FLW']
    print(f'{len(L)} loops, {sum(len(b) for b in L)} instrs')
    for n in names:
        print(f'  {n:36s} {tot[n]:7.0f} cycles   vs single {100*(s/tot[n]-1):5.1f}%   vs M0 {100*(m/tot[n]-1):5.1f}%')
