import os
HERE = os.path.dirname(os.path.abspath(__file__))
os.chdir(HERE)   # corpora (k/, obj/, acc/, tuned/) are addressed relative to this folder
BSG = os.environ.get('BSG_MANYCORE_DIR', os.path.join(HERE, '..', '..', '..'))   # bsg_manycore checkout
import glob, re, importlib.util, collections
spec=importlib.util.spec_from_file_location('relax',os.path.join(HERE,'relax.py')); X=importlib.util.module_from_spec(spec); spec.loader.exec_module(X)
R=X.R; p=X.p
rows=[]
for path in sorted(glob.glob('tuned/*.dis')):
    names={}
    for line in open(path):
        m=re.match(r'^([0-9a-f]+) <(\S+)>:',line)
        if m and not m.group(2).startswith('.L'): names[int(m.group(1),16)]=m.group(2)
    for (pth,addr,body,r) in p.analyze(path):
        if any((i.m=='jal' and i.rd=='x1') or i.m in('jalr','ret','call') for i in body): continue
        fn=names[max(a for a in names if a<=addr)]
        tot,per=X.evaluate([body],['single issue','M0 = int;FP + FLW','M0 + two loads per cycle','M0 + bump with FLW/FSW','any 2-wide'])
        c=collections.Counter(i.k for i in body)
        rows.append((path.split('/')[-1][:-4]+':'+fn,len(body),c,tot))
print(f'{"loop":28s} {"N":>3s} {"fp":>3s} {"flw":>3s} {"fsw":>3s} {"alu":>3s} {"oth":>3s} | {"single":>6s} {"M0":>5s} {"+2ld":>5s} {"+bump":>5s} {"2wide":>5s}')
for (lbl,N,c,t) in sorted(rows,key=lambda r:-r[3]['single issue']):
    oth=N-c['fp']-c['flw']-c['fsw']-c['alu']
    print(f'{lbl[:28]:28s} {N:3d} {c["fp"]:3d} {c["flw"]:3d} {c["fsw"]:3d} {c["alu"]:3d} {oth:3d} | {t["single issue"]:6.0f} {t["M0 = int;FP + FLW"]:5.0f} {t["M0 + two loads per cycle"]:5.0f} {t["M0 + bump with FLW/FSW"]:5.0f} {t["any 2-wide"]:5.0f}')
