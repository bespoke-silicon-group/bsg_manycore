#!/usr/bin/env python3
"""
Static limit study for int+FP dual issue on the vanilla core.

Reads RISC-V disassembly (objdump -d -M numeric[,no-aliases]), finds innermost
loops (a backward branch and everything between it and its target), and counts
how many issue slots each loop body needs when adjacent instructions may be
issued together under a given pairing policy.

A pair must sit in one icache line (4 words), so each body is evaluated at all
four alignments and averaged, unless --exact is given (uses real addresses).
"""
import os
HERE = os.path.dirname(os.path.abspath(__file__))
os.chdir(HERE)   # corpora (k/, obj/, acc/, tuned/) are addressed relative to this folder
BSG = os.environ.get('BSG_MANYCORE_DIR', os.path.join(HERE, '..', '..', '..'))   # bsg_manycore checkout
import re, sys, collections

FP_PURE = {'fadd.s','fsub.s','fmul.s','fsgnj.s','fsgnjn.s','fsgnjx.s','fmin.s','fmax.s',
           'fmadd.s','fmsub.s','fnmsub.s','fnmadd.s','fmv.s','fneg.s','fabs.s'}
FMA3    = {'fmadd.s','fmsub.s','fnmsub.s','fnmadd.s'}
FP_DIV  = {'fdiv.s','fsqrt.s'}
FP2INT  = {'feq.s','flt.s','fle.s','fgt.s','fge.s','fclass.s','fcvt.w.s','fcvt.wu.s','fmv.x.w','fmv.x.s'}
INT2FP  = {'fcvt.s.w','fcvt.s.wu','fmv.w.x','fmv.s.x'}
ILOAD   = {'lw','lh','lb','lbu','lhu'}
ISTORE  = {'sw','sh','sb'}
BRANCH  = {'beq','bne','blt','bge','bltu','bgeu','beqz','bnez','blez','bgez','bltz','bgtz','bgt','ble','bgtu','bleu'}
JUMP    = {'jal','jalr','j','jr','ret','call','tail'}
MUL     = {'mul'}
DIV     = {'div','divu','rem','remu'}

def klass(m):
    if m in FP_PURE: return 'fp'
    if m in FP_DIV:  return 'fdiv'
    if m in FP2INT:  return 'fp2int'
    if m in INT2FP:  return 'int2fp'
    if m == 'flw':   return 'flw'
    if m == 'fsw':   return 'fsw'
    if m in ILOAD:   return 'load'
    if m in ISTORE:  return 'store'
    if m in BRANCH:  return 'branch'
    if m in JUMP:    return 'jump'
    if m in MUL:     return 'mul'
    if m in DIV:     return 'div'
    if m.startswith('csr') or m in ('frcsr','fscsr','frflags','fsflags','frrm','fsrm'): return 'csr'
    if m.startswith('amo') or m.startswith('lr.') or m.startswith('sc.') or m in ('fence','ecall','ebreak','mret'): return 'sys'
    return 'alu'

REG = re.compile(r'\b([xf])(\d+)\b')
LINE = re.compile(r'^\s*([0-9a-f]+):\s+([0-9a-f]{8})\s+(\S+)\s*(.*)$')

class I:
    __slots__=('addr','m','k','rd','srcs','target','text')

def parse(path):
    funcs=[]; cur=[]
    for line in open(path, errors='replace'):
        mo = LINE.match(line)
        if not mo:
            continue
        addr=int(mo.group(1),16); m=mo.group(3); ops=mo.group(4).split('#')[0].split('<')[0].strip()
        i=I(); i.addr=addr; i.m=m; i.k=klass(m); i.text=f'{m} {ops}'
        regs=[a+b for a,b in REG.findall(ops)]
        if i.k in ('store','fsw','branch') :
            i.rd=None; i.srcs=set(regs)
        elif m in ('j','jr','ret','tail'):
            i.rd=None; i.srcs=set(regs)
        else:
            i.rd=regs[0] if regs else None; i.srcs=set(regs[1:])
        i.srcs.discard('x0')
        if i.rd=='x0': i.rd=None
        i.target=None
        if i.k in ('branch','jump'):
            t=re.findall(r'\b([0-9a-f]+)\s*$', ops.replace(',',' '))
            if t:
                try: i.target=int(t[-1],16)
                except: pass
        if cur and addr < cur[-1].addr:   # new function / section restarts addresses
            funcs.append(cur); cur=[]
        cur.append(i)
    if cur: funcs.append(cur)
    return funcs

def innermost_loops(f):
    idx={i.addr:n for n,i in enumerate(f)}
    loops=[]
    for n,i in enumerate(f):
        if i.target is not None and i.target<=i.addr and i.target in idx and i.m not in ('jalr','ret','call'):
            loops.append((idx[i.target],n))
    inner=[]
    for (a,b) in loops:
        if not any((c>=a and d<=b and (c,d)!=(a,b)) for (c,d) in loops):
            inner.append((a,b))
    return sorted(set(inner))

# ---- pairing policies: can instructions a (older) and b (younger) issue together? ----
def dep(a,b):   # b reads or overwrites what a writes
    return a.rd is not None and (a.rd in b.srcs or a.rd==b.rd)

INT_SIMPLE = {'alu','load','store'}

def pol_A(a,b):  # simplest: [int ; fp], int has no control transfer, no FLW/FSW, no MUL
    return a.k in INT_SIMPLE and b.k=='fp'

def pol_B(a,b):  # + [fp ; int], where the (younger) int may be a branch/jump
    return pol_A(a,b) or (a.k=='fp' and b.k in INT_SIMPLE|{'branch','jump'})

def pol_C(a,b):  # + FSW on the int side (uses the FP regfile port that non-FMA ops leave free)
    if pol_B(a,b): return True
    if a.k=='fsw' and b.k=='fp' and b.m not in FMA3: return True
    if a.k=='fp' and b.k=='fsw' and a.m not in FMA3 and not dep(a,b): return True
    return False

def pol_D(a,b):  # + FLW on the int side (needs a second FP regfile write port)
    if pol_C(a,b): return True
    if a.k=='flw' and b.k=='fp' and not dep(a,b): return True
    if a.k=='fp' and b.k=='flw' and not dep(a,b): return True
    return False

MEM = {'load','store','flw','fsw'}
FPANY = {'fp','fdiv','fp2int','int2fp'}
def pol_E(a,b):  # reference: generic 2-wide in-order (one mem op, one FP op, branch only last, independent)
    if a.k in ('branch','jump','csr','sys','div','fdiv') or b.k in ('csr','sys','div','fdiv'): return False
    if a.k in MEM and b.k in MEM: return False
    if a.k in FPANY and b.k in FPANY: return False
    if 'mul' in (a.k,b.k) and (a.k in FPANY or b.k in FPANY or a.k==b.k): return False
    return not dep(a,b)

POLICIES=[('A [int;fp]',pol_A),('B +[fp;int]',pol_B),('C +FSW',pol_C),('D +FLW',pol_D),('E any 2-wide',pol_E)]

def slots(body, pol, align):
    n=0; i=0; N=len(body)
    while i<N:
        same_line = ((i+align)%4)!=3
        if i+1<N and same_line and pol(body[i],body[i+1]): i+=2
        else: i+=1
        n+=1
    return n

def analyze(path, show=False, minfp=1):
    out=[]
    for f in parse(path):
        for (a,b) in innermost_loops(f):
            body=f[a:b+1]
            nfp=sum(1 for i in body if i.k in ('fp','fdiv','fp2int','int2fp','flw','fsw'))
            if nfp<minfp: continue
            res={}
            for name,pol in POLICIES:
                res[name]=sum(slots(body,pol,al) for al in range(4))/4.0
            out.append((path,f[a].addr,body,res))
            if show:
                print(f'--- {path} loop @{f[a].addr:x} ({len(body)} instrs)')
                for i in body: print(f'   {i.addr:5x}: {i.k:7s} {i.text}')
    return out

if __name__=='__main__':
    show='-v' in sys.argv
    files=[a for a in sys.argv[1:] if not a.startswith('-')]
    tot=collections.Counter(); totN=0
    print(f'{"loop":44s} {"N":>3s} ' + ' '.join(f'{n:>13s}' for n,_ in POLICIES))
    for p in files:
        for (path,addr,body,res) in analyze(p,show):
            N=len(body); totN+=N
            for k,v in res.items(): tot[k]+=v
            label=(path.split('/')[-1][:34]+f'@{addr:x}')
            print(f'{label:44s} {N:3d} ' + ' '.join(f'{(1-res[n]/N)*100:12.1f}%' for n,_ in POLICIES))
    if totN:
        print(f'{"ALL (unweighted by trip count)":44s} {totN:3d} ' + ' '.join(f'{(1-tot[n]/totN)*100:12.1f}%' for n,_ in POLICIES))
