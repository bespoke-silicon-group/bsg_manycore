#!/usr/bin/env python3
"""FLW pairing: atomic pairs vs pairs that split in ID when the younger half is not ready."""
import os
HERE = os.path.dirname(os.path.abspath(__file__))
os.chdir(HERE)   # corpora (k/, obj/, acc/, tuned/) are addressed relative to this folder
BSG = os.environ.get('BSG_MANYCORE_DIR', os.path.join(HERE, '..', '..', '..'))   # bsg_manycore checkout
import glob, importlib.util
spec=importlib.util.spec_from_file_location('timing',os.path.join(HERE,'timing.py')); T=importlib.util.module_from_spec(spec); spec.loader.exec_module(T)
p=T.p; lat=T.lat
def A(a,b):      return p.pol_A(a,b)
def A_flw(a,b):  return p.pol_A(a,b) or (a.k=='flw' and b.k=='fp' and not p.dep(a,b))
def B(a,b):      return p.pol_B(a,b)
def B_flw(a,b):  return p.pol_B(a,b) or (a.k=='flw' and b.k=='fp' and not p.dep(a,b)) or (a.k=='fp' and b.k=='flw' and not p.dep(a,b))
POL=[('int;fp',A),('int;fp +FLW',A_flw),('either order',B),('either +FLW',B_flw)]

def cyc(body, pol, align, split, iters=80, warm=40, tr=None):
    N=len(body); last={}; t=0; i=0; mark={}
    def ready(ins):
        r=0
        for s in ins.srcs:
            if s in last:
                tp,pi=last[s]; r=max(r,tp+lat(pi,ins,s))
        return r
    while i<N*iters:
        pos=i%N; a=body[pos]
        if pos==0: mark[i//N]=t
        dual = pol is not None and pos+1<N and ((pos+align)%4)!=3 and pol(a,body[pos+1])
        Ta=max(t,ready(a))
        if dual and split and ready(body[pos+1])>Ta: dual=False     # older half goes alone
        if dual:
            b=body[pos+1]; Tt=max(Ta,ready(b))
            if a.rd: last[a.rd]=(Tt,a)
            if b.rd: last[b.rd]=(Tt,b)
            if tr is not None and i//N==warm: tr.append((Tt,a.text+'  ||  '+b.text))
            i+=2
        else:
            Tt=Ta
            if a.rd: last[a.rd]=(Tt,a)
            if tr is not None and i//N==warm: tr.append((Tt,a.text))
            i+=1
        t=Tt+1
    return (mark[iters-1]-mark[warm])/(iters-1-warm)

def loops_of(paths):
    out=[]
    for path in paths:
        for (pth,addr,body,res) in p.analyze(path):
            if any((i.m=='jal' and i.rd=='x1') or i.m in('jalr','ret','call') for i in body): continue
            out.append((path,addr,body))
    return out

def report(title,paths):
    L=loops_of(paths)
    base=sum(cyc(b,None,0,False) for _,_,b in L)
    print(f'\n== {title}')
    for name,pol in POL:
        r=[]
        for split in (False,True):
            cy=sum(sum(cyc(b,pol,al,split) for al in range(4))/4 for _,_,b in L)
            r.append(100*(base/cy-1))
        print(f'   {name:14s}: atomic pair {r[0]:4.1f}%   split-when-stalled {r[1]:4.1f}%')
    return L

if __name__=='__main__':
    report('repo saxpy listings (bsg_vanilla_2020 tune)', sorted(glob.glob(BSG+'/software/spmd/*/snippets/*.md')))
    L=report('FP kernels, GCC13 -O2 -mtune=rocket', ['k/kernels.rocket.dis']+sorted(glob.glob('obj/*.rocket.dis')))
    report('FP kernels, GCC13 -O2 -funroll-loops -mtune=rocket', ['k/kernels.rocket-funroll-loops.dis'])
    report('FP kernels, GCC13 -O2 -mtune=sifive-7-series', ['k/kernels.sifive-7-series.dis']+sorted(glob.glob('obj/*.sifive-7-series.dis')))
    report('FP kernels, GCC13 -O2 -funroll-loops -mtune=sifive-7-series', ['k/kernels.sifive-7-series-funroll-loops.dis'])
    # where does atomic FLW pairing lose to no FLW pairing?
    print('\nloops where atomic [FLW;fp] pairing is slower than not pairing FLW (rocket set):')
    for path,addr,b in L:
        a0=sum(cyc(b,A,al,False) for al in range(4))/4; a1=sum(cyc(b,A_flw,al,False) for al in range(4))/4
        if a1>a0+1e-9: print(f'   {path.split("/")[-1][:28]:28s} @{addr:x}: {len(b)} instrs, {a0:.2f} -> {a1:.2f} cycles/iter')
