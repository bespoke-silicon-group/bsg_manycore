import os
HERE = os.path.dirname(os.path.abspath(__file__))
os.chdir(HERE)   # corpora (k/, obj/, acc/, tuned/) are addressed relative to this folder
BSG = os.environ.get('BSG_MANYCORE_DIR', os.path.join(HERE, '..', '..', '..'))   # bsg_manycore checkout
import importlib.util
spec=importlib.util.spec_from_file_location('relax',os.path.join(HERE,'relax.py')); X=importlib.util.module_from_spec(spec); spec.loader.exec_module(X)
R=X.R; p=X.p; OR=X.OR
def addi(i): return i.m=='addi'
def b_flw_fsw(a,b): return a.k in ('flw','fsw') and addi(b)           # memory op first: never dependent
def b_flw(a,b):     return a.k=='flw' and addi(b)
X.MACH={
 'single issue': None,
 'M0 = int;FP + FLW': X.m0,
 'bump: any 1-source ALU, FLW/FSW, either order': OR(X.m0,X.bump_mem),
 'bump: addi after FLW or FSW': OR(X.m0,b_flw_fsw),
 'bump: addi after FLW only':   OR(X.m0,b_flw),
}
L=R.loops_of(['tuned/kernels.dis','tuned/red.dis'])
tot,per=X.evaluate(L,list(X.MACH))
m=tot['M0 = int;FP + FLW']
for n in X.MACH: print(f'{n:48s} {tot[n]:5.0f} cycles  vs M0 {100*(m/tot[n]-1):4.1f}%')
na=sum(1 for b in L for i in b if i.m=='addi'); nalu=sum(1 for b in L for i in b if i.k=='alu'); N=sum(len(b) for b in L)
print(f'addi is {100*na/N:.0f}% of instructions ({100*na/nalu:.0f}% of ALU ops)')
