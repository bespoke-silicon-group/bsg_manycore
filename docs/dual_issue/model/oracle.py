#!/usr/bin/env python3
"""
What could a scheduler tuned for the dual-issue core get?  Greedy list scheduling of
each loop body (dependencies, memory order and the closing branch respected, no
motion across iterations), then the same latency model as timing.py.
Compares, against the code exactly as compiled on single issue:
  S  single issue, re-scheduled          (how much is just scheduling)
  IF int+FP dual issue, re-scheduled     (either order; int side = ALU / int load / int store / closing branch)
  2W generic 2-wide, re-scheduled        (one mem op, one FP op, independent, branch last)
"""
import os
HERE = os.path.dirname(os.path.abspath(__file__))
os.chdir(HERE)   # corpora (k/, obj/, acc/, tuned/) are addressed relative to this folder
BSG = os.environ.get('BSG_MANYCORE_DIR', os.path.join(HERE, '..', '..', '..'))   # bsg_manycore checkout
import sys, re, glob, collections, importlib.util
spec=importlib.util.spec_from_file_location('timing',os.path.join(HERE,'timing.py')); T=importlib.util.module_from_spec(spec); spec.loader.exec_module(T)
p=T.p; lat=T.lat
MEM={'load','store','flw','fsw'}; STORES={'store','fsw'}; CTL={'branch','jump'}
FPANY={'fp','fdiv','fp2int','int2fp'}

def build_deps(body):
    N=len(body); hard=[set() for _ in range(N)]; order=[set() for _ in range(N)]
    for j in range(N):
        b=body[j]
        for i in range(j):
            a=body[i]
            if (a.rd and (a.rd in b.srcs or a.rd==b.rd)) or (b.rd and b.rd in a.srcs): hard[j].add(i)
            elif a.k in MEM and b.k in MEM and (a.k in STORES or b.k in STORES): hard[j].add(i)
            elif a.k in CTL: hard[j].add(i)
            elif b.k in CTL: order[j].add(i)
    return hard,order

def prio(body,hard):
    N=len(body); h=[1]*N
    for j in range(N-1,-1,-1):
        for i in hard[j]:
            a=body[i]; b=body[j]
            w = max([lat(a,b,s) for s in b.srcs if s==a.rd] or [1])
            h[i]=max(h[i],h[j]+w)
    return h

def can_pair(mode,a,b):
    if mode=='IF':
        fa,fb = a.k=='fp', b.k=='fp'
        if fa==fb: return False
        other = b if fa else a
        return other.k in ('alu','load','store','branch')
    if mode=='2W':
        if a.k in ('csr','sys','div','fdiv') or b.k in ('csr','sys','div','fdiv'): return False
        if a.k in MEM and b.k in MEM: return False
        if a.k in FPANY and b.k in FPANY: return False
        if 'mul' in (a.k,b.k) and (a.k in FPANY or b.k in FPANY or a.k==b.k): return False
        if a.k in CTL and b.k in CTL: return False
        return True
    return False

def run(body,mode,iters=60,warm=30):
    N=len(body); hard,order=build_deps(body); h=prio(body,hard)
    last={}; t=0; mark={}
    def ready(ins):
        r=0
        for s in ins.srcs:
            if s in last:
                tp,pi=last[s]; r=max(r,tp+lat(pi,ins,s))
        return r
    for it in range(iters):
        mark[it]=t; done=set()
        while len(done)<N:
            avail=[j for j in range(N) if j not in done and hard[j]<=done and order[j]<=done]
            rdy=[j for j in avail if ready(body[j])<=t]
            if not rdy:
                t=min(ready(body[j]) for j in avail); continue
            a=max(rdy,key=lambda j:(h[j],-j)); picks=[a]
            if mode in ('IF','2W'):
                cands=[]
                for j in range(N):
                    if j in done or j==a: continue
                    if not hard[j]<=done: continue                 # true/anti/memory deps must already be issued
                    if not order[j]<=(done|{a}): continue          # the closing branch may ride with the last instruction
                    if body[a].k in CTL: continue
                    if ready(body[j])>t: continue
                    if can_pair(mode,body[a],body[j]): cands.append(j)
                if cands: picks.append(max(cands,key=lambda j:(h[j],-j)))
            for j in picks:
                if body[j].rd: last[body[j].rd]=(t,body[j])
                done.add(j)
            t+=1
    return (mark[iters-1]-mark[warm])/(iters-1-warm)

def study(paths,title):
    agg=collections.defaultdict(float)
    for path in paths:
        for (pth,addr,body,res) in p.analyze(path):
            if any((i.m=='jal' and i.rd=='x1') or i.m in('jalr','ret','call') for i in body): continue
            agg['base']+=T.cycles_per_iter(body,None,0)
            agg['B']+=sum(T.cycles_per_iter(body,p.pol_B,al) for al in range(4))/4
            for m in ('S','IF','2W'): agg[m]+=run(body,m)
    b=agg['base']
    print(f'{title:58s} as-compiled int+FP(both orders): {(b/agg["B"]-1)*100:4.1f}% | rescheduled: single {(b/agg["S"]-1)*100:4.1f}%  int+FP {(b/agg["IF"]-1)*100:4.1f}%  2-wide {(b/agg["2W"]-1)*100:4.1f}%')

if __name__=='__main__':
    study(sorted(glob.glob(BSG+'/software/spmd/*/snippets/*.md')),'repo saxpy listings (bsg_vanilla_2020)')
    for tag in ['rocket','rocket-funroll-loops']:
        extra = sorted(glob.glob('obj/*.%s.dis'%tag))
        study(['k/kernels.%s.dis'%tag]+extra,'FP kernels, GCC13 -mtune=%s'%tag)
