import os
HERE = os.path.dirname(os.path.abspath(__file__))
os.chdir(HERE)   # corpora (k/, obj/, acc/, tuned/) are addressed relative to this folder
BSG = os.environ.get('BSG_MANYCORE_DIR', os.path.join(HERE, '..', '..', '..'))   # bsg_manycore checkout
import importlib.util
spec=importlib.util.spec_from_file_location('relax',os.path.join(HERE,'relax.py')); X=importlib.util.module_from_spec(spec); spec.loader.exec_module(X)
R=X.R; p=X.p; OR=X.OR
def base(a,b):      return a.k in ('alu','load','store') and b.k=='fp'
def xsrc(i):        return set(s for s in i.srcs if s[0]=='x')
def bump_same(a,b): return a.k in ('flw','fsw') and b.m=='addi' and len(b.srcs)==1 and next(iter(b.srcs)) in a.srcs
def two_same(a,b):  return a.k=='flw' and b.k=='flw' and xsrc(a)==xsrc(b) and len(xsrc(a))==1 and a.rd!=b.rd
X.MACH={
 'single issue': None,
 'int;FP': base,
 'int;FP + FLW  (M0)': X.m0,
 'M0 + two FLWs, any bases': OR(X.m0,X.two_ld),
 'M0 + two FLWs, same base register': OR(X.m0,two_same),
 'M0 + bump (same pointer)': OR(X.m0,bump_same),
 'M0 + FP-then-int order': OR(X.m0,X.fp_first),
 'M0 + FSW rides (non-FMA)': OR(X.m0,X.fsw_nf),
 'M0 + bump + FSW rides': OR(X.m0,bump_same,X.fsw_nf),
 'M0 + bump + FSW rides + two FLWs same base': OR(X.m0,bump_same,X.fsw_nf,two_same),
}
L=R.loops_of(['tuned/kernels.dis','tuned/red.dis'])
tot,per=X.evaluate(L,list(X.MACH))
s=tot['single issue']; m=tot['int;FP + FLW  (M0)']
for n in X.MACH: print(f'{n:44s} {tot[n]:5.0f} cycles   vs single {100*(s/tot[n]-1):5.1f}%   vs M0 {100*(m/tot[n]-1):5.1f}%')
