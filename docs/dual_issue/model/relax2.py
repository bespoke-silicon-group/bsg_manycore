import os
HERE = os.path.dirname(os.path.abspath(__file__))
os.chdir(HERE)   # corpora (k/, obj/, acc/, tuned/) are addressed relative to this folder
BSG = os.environ.get('BSG_MANYCORE_DIR', os.path.join(HERE, '..', '..', '..'))   # bsg_manycore checkout
import glob, sys, importlib.util
spec=importlib.util.spec_from_file_location('relax',os.path.join(HERE,'relax.py')); X=importlib.util.module_from_spec(spec); spec.loader.exec_module(X)
R=X.R; p=X.p; OR=X.OR
def any_alu_mem(a,b): return ((a.k=='alu' and b.k in p.MEM) or (a.k in p.MEM and b.k=='alu')) and not p.dep(a,b)
X.MACH.update({
 'M0 + bump + two loads':           OR(X.m0,X.bump_mem,X.two_ld),
 'M0 + branch rides with FLW/FSW':  OR(X.m0,X.mem_br),
 'M0 + bump + branch w/ FLW/FSW':   OR(X.m0,X.bump_mem,X.mem_br),
 'M0 + any ALU with any mem op':    OR(X.m0,any_alu_mem),
})
L=R.loops_of(['tuned/kernels.dis','tuned/red.dis'])
names=list(X.MACH)
tot,per=X.evaluate(L,names)
s=tot['single issue']; m=tot['M0 = int;FP + FLW']
import collections
c=collections.Counter(i.k for b in L for i in b); N=sum(c.values())
print(f'{len(L)} restrict-qualified loops, {N} instrs: ' + ', '.join(f'{k} {100*v/N:.0f}%' for k,v in c.most_common(6)))
for n in names: print(f'  {n:36s} {tot[n]:6.0f} cycles   vs single {100*(s/tot[n]-1):5.1f}%   vs M0 {100*(m/tot[n]-1):5.1f}%')
print('\nlatency changes on M0:')
for label,cfg in (('FP->FSW 4->3',{'fp_fsw':3}),('FLW->FP 3->2',{'flw_fp':2}),('FP->FP 3->2',{'fp_fp':2})):
    X.LATCFG.update({'fp_fsw':4,'flw_fp':3,'fp_fp':3}); X.LATCFG.update(cfg)
    t2,_=X.evaluate(L,['M0 = int;FP + FLW'])
    print(f'  {label:36s} {t2["M0 = int;FP + FLW"]:6.0f} cycles   vs M0 {100*(m/t2["M0 = int;FP + FLW"]-1):5.1f}%')
