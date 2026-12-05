import os
HERE = os.path.dirname(os.path.abspath(__file__))
os.chdir(HERE)   # corpora (k/, obj/, acc/, tuned/) are addressed relative to this folder
BSG = os.environ.get('BSG_MANYCORE_DIR', os.path.join(HERE, '..', '..', '..'))   # bsg_manycore checkout
import sys, importlib.util
spec=importlib.util.spec_from_file_location('relax',os.path.join(HERE,'relax.py')); X=importlib.util.module_from_spec(spec); spec.loader.exec_module(X)
R=X.R; p=X.p; OR=X.OR; T=X.T
def base(a,b):      return a.k in ('alu','load','store') and b.k=='fp'
def bump_same(a,b): return a.k in ('flw','fsw') and b.m=='addi' and len(b.srcs)==1 and next(iter(b.srcs)) in a.srcs
REMOTE=int(sys.argv[1]) if len(sys.argv)>1 else 0
if REMOTE:
    old=X.lat
    def lat(prod,cons,reg):
        if prod.k=='flw': return REMOTE+(1 if cons.k=='fsw' else 0)
        if prod.k=='load': return REMOTE
        return old(prod,cons,reg)
    X.lat=lat; T.lat=lat; R.lat=lat
X.MACH={
 'single issue': None,
 'int;FP': base,
 'int;FP + bump': OR(base,bump_same),
 'int;FP + FLW': X.m0,
 'int;FP + FLW + bump': OR(X.m0,bump_same),
 'int;FP + FLW + bump + FSW': OR(X.m0,bump_same,X.fsw_nf),
 'any 2-wide': p.pol_E,
}
L=R.loops_of(['tuned/kernels.dis','tuned/red.dis'])
tot,per=X.evaluate(L,list(X.MACH))
s=tot['single issue']
print('remote-load latency %d'%REMOTE if REMOTE else 'local data')
for n in X.MACH: print(f'  {n:28s} {tot[n]:6.0f} cycles   vs single {100*(s/tot[n]-1):5.1f}%')
