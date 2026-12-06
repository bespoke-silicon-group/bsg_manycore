#!/usr/bin/env python3
"""
Rescheduled comparison.  For each loop body, generate candidate instruction orders with a
greedy list scheduler (several pairing assumptions and priorities), then evaluate every
candidate with the *hardware* pairing rule (adjacent in the binary, same 4-word icache line,
pair issues as a unit) and keep the best order for each machine.  Loop heads are line-aligned.

Baseline is the best order for the single-issue core, so the numbers are what the hardware adds
once the schedule is tuned for each machine.
  keep : keeps the compiler's register assignment (anti/output dependencies constrain motion)
  ren  : registers renamed within the iteration (what a pre-RA scheduler sees)
"""
import os
HERE = os.path.dirname(os.path.abspath(__file__))
os.chdir(HERE)   # corpora (k/, obj/, acc/, tuned/) are addressed relative to this folder
BSG = os.environ.get('BSG_MANYCORE_DIR', os.path.join(HERE, '..', '..', '..'))   # bsg_manycore checkout
import glob, importlib.util
spec=importlib.util.spec_from_file_location('timing',os.path.join(HERE,'timing.py')); T=importlib.util.module_from_spec(spec); spec.loader.exec_module(T)
p=T.p; lat=T.lat
MEM={'load','store','flw','fsw'}; STORES={'store','fsw'}; CTL={'branch','jump'}; FPANY={'fp','fdiv','fp2int','int2fp'}

class V: pass
def view(body, rename):
    N=len(body); out=[]
    lastdef={}
    for j,i in enumerate(body):
        if i.rd: lastdef[i.rd]=j
    cur={}
    for j,i in enumerate(body):
        v=V(); v.k=i.k; v.m=i.m; v.text=i.text; v.idx=j; v.hard=set(); v.order=set(); v.carried=set()
        if rename:
            s2=set()
            for s in i.srcs:
                if s in cur: s2.add(f'{s}#{cur[s]}'); v.hard.add(cur[s])
                elif s in lastdef: s2.add(f'{s}#{lastdef[s]}'); v.carried.add(lastdef[s])
                else: s2.add(s)
            v.srcs=s2; v.rd=f'{i.rd}#{j}' if i.rd else None
            if i.rd: cur[i.rd]=j
        else:
            v.srcs=set(i.srcs); v.rd=i.rd
        out.append(v)
    for j in range(N):
        b=out[j]
        if rename:
            for d in b.carried:
                if d>j: out[d].hard.add(j)      # last-iteration value must be read before it is redefined
        for i in range(j):
            a=out[i]
            if not rename and ((a.rd and (a.rd in b.srcs or a.rd==b.rd)) or (b.rd and b.rd in a.srcs)): b.hard.add(i)
            elif a.k in MEM and b.k in MEM and (a.k in STORES or b.k in STORES): b.hard.add(i)
            elif a.k in CTL: b.hard.add(i)
            elif b.k in CTL: b.order.add(i)
    return out

def prio(vw):
    N=len(vw); h=[1]*N
    for j in range(N-1,-1,-1):
        for i in vw[j].hard:
            if i<j:
                w=max([lat(vw[i],vw[j],s) for s in vw[j].srcs if s==vw[i].rd] or [1]); h[i]=max(h[i],h[j]+w)
    return h

def partner_ok(mode,a,b):
    if mode=='2W':
        if a.k in ('csr','sys','div','fdiv') or b.k in ('csr','sys','div','fdiv'): return False
        if a.k in MEM and b.k in MEM: return False
        if a.k in FPANY and b.k in FPANY: return False
        if 'mul' in (a.k,b.k) and (a.k in FPANY or b.k in FPANY or a.k==b.k): return False
        return not (a.k in CTL and b.k in CTL)
    fa,fb=a.k=='fp',b.k=='fp'
    if fa==fb: return False
    o=b if fa else a
    ok={'alu','load','store'}
    if 'B' in mode: ok=ok|{'branch'}
    if 'L' in mode: ok=ok|{'flw'}
    return o.k in ok

def gen(vw, mode, by_orig, align_aware):
    """greedy list schedule; returns the emitted static order (list of indices)"""
    N=len(vw); h=prio(vw); last={}; t=0; order=[]
    key=(lambda j:(-j,)) if by_orig else (lambda j:(h[j],-j))
    def ready(v):
        r=0
        for s in v.srcs:
            if s in last: tp,pi=last[s]; r=max(r,tp+lat(pi,v,s))
        return r
    for it in range(12):
        done=set(); emitted=[]; off=0
        while len(done)<N:
            avail=[j for j in range(N) if j not in done and vw[j].hard<=done and vw[j].order<=done]
            rdy=[j for j in avail if ready(vw[j])<=t]
            if not rdy: t=min(ready(vw[j]) for j in avail); continue
            a=max(rdy,key=key); picks=[a]
            if mode!='S' and not (align_aware and off==3) and vw[a].k not in CTL:
                c=[j for j in range(N) if j not in done and j!=a and vw[j].hard<=done and vw[j].order<=(done|{a})
                   and ready(vw[j])<=t and partner_ok(mode,vw[a],vw[j])]
                if c: picks.append(max(c,key=key))
            if len(picks)==2:      # int half first, unless it is the closing branch
                x,y=picks
                if vw[y].k in CTL: picks=[x,y]
                elif vw[x].k in CTL: picks=[y,x]
                elif vw[x].k=='fp' and vw[y].k!='fp': picks=[y,x]
            for j in picks:
                if vw[j].rd: last[vw[j].rd]=(t,vw[j])
                done.add(j); emitted.append(j)
            off=(off+len(picks))%4; t+=1
        order=emitted
    return order

A=p.pol_A; B=p.pol_B
def A_flw(a,b): return A(a,b) or (a.k=='flw' and b.k=='fp' and not p.dep(a,b))
def B_flw(a,b): return B(a,b) or (a.k=='flw' and b.k=='fp' and not p.dep(a,b)) or (a.k=='fp' and b.k=='flw' and not p.dep(a,b))
MACH=[('single',None),('int;FP',A),('int;FP +FLW',A_flw),('either order',B),('either +FLW',B_flw),('any 2-wide',p.pol_E)]

def legal(vw,order):
    pos={j:n for n,j in enumerate(order)}
    return all(pos[i]<pos[j] for j in range(len(vw)) for i in (vw[j].hard|vw[j].order))

def best(body, rename):
    vw=view(body,rename); cands=[list(range(len(vw)))]
    for mode in ('S','A','AL','AB','ABL','2W'):
        for by_orig in (False,True):
            for aa in (False,True):
                o=gen(vw,mode,by_orig,aa)
                if o not in cands and legal(vw,o): cands.append(o)
    res={}
    for name,pol in MACH:
        res[name]=min(T.cycles_per_iter([vw[j] for j in o],pol,0) for o in cands)
    res['asis']=T.cycles_per_iter(vw,None,0)
    return res

def loops_of(paths):
    out=[]
    for path in paths:
        for (pth,addr,body,r) in p.analyze(path):
            if any((i.m=='jal' and i.rd=='x1') or i.m in('jalr','ret','call') for i in body): continue
            out.append(body)
    return out

def report(title,paths):
    L=loops_of(paths); print(f'\n== {title} ({len(L)} loops)')
    for rename in (False,True):
        tot={}
        for b in L:
            for k,v in best(b,rename).items(): tot[k]=tot.get(k,0)+v
        s=tot['single']
        print(f'  [{"ren " if rename else "keep"}] rescheduling alone on single issue: {100*(tot["asis"]/s-1):4.1f}%   then, over that: ' +
              '  '.join(f'{n} {100*(s/tot[n]-1):4.1f}%' for n,_ in MACH[1:]))

if __name__=='__main__':
    report('repo saxpy listings (bsg_vanilla_2020 tune)', sorted(glob.glob(BSG+'/software/spmd/*/snippets/*.md')))
    report('FP kernels, GCC13 -O2', ['k/kernels.rocket.dis']+sorted(glob.glob('obj/*.rocket.dis')))
    report('FP kernels, GCC13 -O2 -funroll-loops', ['k/kernels.rocket-funroll-loops.dis'])
