#!/usr/bin/env python3
"""
Steady-state cycles/iteration of a loop body on the vanilla core's issue rules,
single issue vs. dual issue under each pairing policy (local-DMEM data, correctly
predicted loop branch; i.e. the compute-bound best case for dual issue).

Latencies (producer in ID at t -> earliest cycle a dependent can be in ID and issue),
taken from the stall/forwarding logic in vanilla_core.sv:
  int ALU -> int              : t+1   (EXE forward)
  local load, mul -> int      : t+2   (stall_depend_local_load / stall_depend_imul, MEM forward)
  any int -> FP op (rs1)      : t+4   (stall_bypass_fp_rs1: wait for the regfile)
  fpu_float, local FLW -> FP  : t+3   (stall_bypass_fp_frs, forward from FP_WB)
  fpu_float, local FLW -> FSW : t+4   (stall_bypass_int_frs2: wait for the regfile)
"""
import os
HERE = os.path.dirname(os.path.abspath(__file__))
os.chdir(HERE)   # corpora (k/, obj/, acc/, tuned/) are addressed relative to this folder
BSG = os.environ.get('BSG_MANYCORE_DIR', os.path.join(HERE, '..', '..', '..'))   # bsg_manycore checkout
import sys, re, glob, collections, importlib.util
spec=importlib.util.spec_from_file_location('pairs',os.path.join(HERE,'pairs.py')); p=importlib.util.module_from_spec(spec); spec.loader.exec_module(p)

def loops(f):
    idx={i.addr:n for n,i in enumerate(f)}
    L=[]
    for n,i in enumerate(f):
        if i.target is not None and i.target<=i.addr and i.target in idx and i.m in p.BRANCH|{'jal','j'} and not (i.m=='jal' and i.rd=='x1'):
            L.append((idx[i.target],n))
    return sorted(set((a,b) for (a,b) in L if not any((c>=a and d<=b and (c,d)!=(a,b)) for (c,d) in L)))
p.innermost_loops=loops

def lat(prod, cons, reg):
    if reg[0]=='x':
        if cons.k=='int2fp': return 4
        if prod.k in ('load','mul'): return 2
        if prod.k=='div': return 34
        return 1
    if prod.k=='fdiv': return 20
    return 4 if cons.k=='fsw' else 3

def cycles_per_iter(body, pol, align, iters=80, warm=40):
    N=len(body); last={}          # reg -> (issue time, producer instr)
    t=0; i=0; total=N*iters; mark={}
    def ready(ins):
        r=0
        for s in ins.srcs:
            if s in last:
                tp,pi=last[s]; r=max(r,tp+lat(pi,ins,s))
        return r
    while i<total:
        pos=i%N; a=body[pos]
        if pos==0: mark[i//N]=t
        dual = pol is not None and pos+1<N and ((pos+align)%4)!=3 and pol(a,body[pos+1])
        if dual:
            b=body[pos+1]; T=max(t,ready(a),ready(b))
            if a.rd: last[a.rd]=(T,a)
            if b.rd: last[b.rd]=(T,b)
            i+=2
        else:
            T=max(t,ready(a))
            if a.rd: last[a.rd]=(T,a)
            i+=1
        t=T+1
    return (mark[iters-1]-mark[warm])/(iters-1-warm)

def study(paths, title, per_loop=False):
    agg=collections.defaultdict(float); rows=[]
    for path in paths:
        names={}
        for line in open(path, errors='replace'):
            m=re.match(r'^([0-9a-f]+) <(\S+)>:',line)
            if m: names[int(m.group(1),16)]=m.group(2)
        for (pth,addr,body,res) in p.analyze(path):
            if any((i.m=='jal' and i.rd=='x1') or i.m in('jalr','ret','call') for i in body): continue
            base=cycles_per_iter(body,None,0)
            r={'base':base}
            for name,pol in p.POLICIES:
                r[name]=sum(cycles_per_iter(body,pol,al) for al in range(4))/4
            fn=max([a for a in names if a<=addr], default=None)
            rows.append((path.split('/')[-1].split('.')[0][:18]+':'+names.get(fn,'?')[:10],len(body),r))
            for k,v in r.items(): agg[k]+=v
            agg['N']+=len(body)
    print(f'\n== {title} ==')
    hdr=f'{"loop":30s} {"N":>3s} {"cyc/it":>7s} ' + ' '.join(f'{n:>13s}' for n,_ in p.POLICIES)
    print(hdr)
    if per_loop:
        for (lbl,N,r) in rows:
            print(f'{lbl:30s} {N:3d} {r["base"]:7.1f} ' + ' '.join(f'{(r["base"]/r[n]-1)*100:12.1f}%' for n,_ in p.POLICIES))
    print(f'{"ALL loops (sum of cyc/iter)":30s} {int(agg["N"]):3d} {agg["base"]:7.1f} ' + ' '.join(f'{(agg["base"]/agg[n]-1)*100:12.1f}%' for n,_ in p.POLICIES))

if __name__=='__main__':
    snip=sorted(glob.glob(BSG+'/software/spmd/*/snippets/*.md'))
    study(snip,'saxpy listings shipped in the repo (-mtune=bsg_vanilla_2020): speedup, local data')
    for tag in ['rocket','sifive-7-series']:
        study(['k/kernels.%s.dis'%tag]+sorted(glob.glob('obj/*.%s.dis'%tag)), 'FP kernels, stock GCC 13 -O2 -ffast-math -mtune=%s: speedup, local data'%tag, per_loop=(tag=='rocket'))
    for tag in ['rocket-funroll-loops','sifive-7-series-funroll-loops']:
        study(['k/kernels.%s.dis'%tag], 'same kernels, -mtune=%s'%tag)
