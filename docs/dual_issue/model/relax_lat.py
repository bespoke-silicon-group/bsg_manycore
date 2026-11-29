import os
HERE = os.path.dirname(os.path.abspath(__file__))
os.chdir(HERE)   # corpora (k/, obj/, acc/, tuned/) are addressed relative to this folder
BSG = os.environ.get('BSG_MANYCORE_DIR', os.path.join(HERE, '..', '..', '..'))   # bsg_manycore checkout
import glob, sys, importlib.util
spec=importlib.util.spec_from_file_location('relax',os.path.join(HERE,'relax.py')); X=importlib.util.module_from_spec(spec); spec.loader.exec_module(X)
R=X.R
L=R.loops_of(sorted(glob.glob('tuned/*.dis')))
names=['single issue','M0 = int;FP + FLW','any 2-wide']
ref=None
for label,cfg in (('as is (FP->FSW 4, FLW->FP 3, FP->FP 3)',{}),('FP->FSW 3 (forward into FSW)',{'fp_fsw':3}),('FLW->FP 2',{'flw_fp':2}),('FP->FP 2',{'fp_fp':2}),('FP->FSW 3 and FLW->FP 2',{'fp_fsw':3,'flw_fp':2})):
    X.LATCFG.update({'fp_fsw':4,'flw_fp':3,'fp_fp':3}); X.LATCFG.update(cfg)
    tot,per=X.evaluate(L,names)
    if ref is None: ref=dict(tot)
    print(f'{label:40s} ' + '   '.join(f'{n.split(" =")[0]}: {tot[n]:5.0f} ({100*(ref[n]/tot[n]-1):4.1f}%)' for n in names))
