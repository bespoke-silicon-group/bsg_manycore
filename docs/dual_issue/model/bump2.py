import os
HERE = os.path.dirname(os.path.abspath(__file__))
os.chdir(HERE)   # corpora (k/, obj/, acc/, tuned/) are addressed relative to this folder
BSG = os.environ.get('BSG_MANYCORE_DIR', os.path.join(HERE, '..', '..', '..'))   # bsg_manycore checkout
import importlib.util
spec=importlib.util.spec_from_file_location('relax',os.path.join(HERE,'relax.py')); X=importlib.util.module_from_spec(spec); spec.loader.exec_module(X)
R=X.R; p=X.p; OR=X.OR
def addi(i): return i.m=='addi'
def same_ptr(a,b): return len(b.srcs)==1 and next(iter(b.srcs)) in a.srcs      # addi reads the register the load/store uses as its base
def any_src(a,b):   return a.k in ('flw','fsw') and addi(b)
def same_mem(a,b):  return a.k in ('flw','fsw') and addi(b) and same_ptr(a,b)
def same_flw(a,b):  return a.k=='flw' and addi(b) and same_ptr(a,b)
X.MACH={
 'single issue': None,
 'M0 = int;FP + FLW': X.m0,
 'addi after FLW/FSW, any source register':      OR(X.m0,any_src),
 'addi after FLW/FSW, same pointer as the base': OR(X.m0,same_mem),
 'addi after FLW only, same pointer':            OR(X.m0,same_flw),
}
L=R.loops_of(['tuned/kernels.dis','tuned/red.dis'])
tot,per=X.evaluate(L,list(X.MACH))
m=tot['M0 = int;FP + FLW']
for n in X.MACH: print(f'{n:46s} {tot[n]:5.0f} cycles  vs M0 {100*(m/tot[n]-1):4.1f}%')
# how many addi's are self-increments of a register that some load/store in the loop uses as base?
na=nb=0
for b in L:
    bases=set(s for i in b if i.k in ('flw','fsw','load','store') for s in i.srcs if s[0]=='x')
    for i in b:
        if i.m=='addi':
            na+=1
            if i.srcs and next(iter(i.srcs)) in bases: nb+=1
print(f'{nb} of {na} addi instructions read a register that a load/store in the same loop uses as its base')
