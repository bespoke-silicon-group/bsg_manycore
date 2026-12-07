#!/usr/bin/env python3
"""Mini RV32IMAF assembler and random program generator for the single-tile testbench.

Programs are position dependent (word 0 at PC 0) and built from raw encodings so that
every address is known to the generator.  All control flow is forward or bounded, all
memory accesses stay inside known windows, so every program terminates and its final
state does not depend on timing.
"""
import random, struct, sys

# ---------------------------------------------------------------- encoders
def R(op, f3, f7, rd, rs1, rs2): return (f7 << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op
def I(op, f3, rd, rs1, imm): return ((imm & 0xfff) << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op
def S(op, f3, rs1, rs2, imm):
    imm &= 0xfff
    return ((imm >> 5) << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | ((imm & 0x1f) << 7) | op
def B(f3, rs1, rs2, off):
    off &= 0x1fff
    return (((off >> 12) & 1) << 31) | (((off >> 5) & 0x3f) << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) \
        | (((off >> 1) & 0xf) << 8) | (((off >> 11) & 1) << 7) | 0x63
def U(op, rd, imm20): return ((imm20 & 0xfffff) << 12) | (rd << 7) | op
def J(rd, off):
    off &= 0x1fffff
    return (((off >> 20) & 1) << 31) | (((off >> 1) & 0x3ff) << 21) | (((off >> 11) & 1) << 20) \
        | (((off >> 12) & 0xff) << 12) | (rd << 7) | 0x6f

OP, OPI, LOAD, STORE, LUI, AUIPC, JALR, SYSTEM, AMO, MISC = 0x33, 0x13, 0x03, 0x23, 0x37, 0x17, 0x67, 0x73, 0x2f, 0x0f
OPFP, LOADFP, STOREFP = 0x53, 0x07, 0x27
NOP = 0x13

CSR_FFLAGS, CSR_FRM, CSR_FCSR = 1, 2, 3
CSR_MSTATUS, CSR_MIE, CSR_MIP, CSR_MEPC = 0x300, 0x304, 0x344, 0x341
CSR_CREDIT, CSR_BARCFG, CSR_BAR_PI, CSR_BAR_PO = 0xfc0, 0xfc1, 0xfc2, 0xfc3

HOST = 0x40100000          # global EVA of host (y=0, x=16), epa 0
def host_addr(epa): return HOST + (epa << 2)
FINISH_EPA = 0x3ab4
DMEM_BASE = 0x800          # x2
DRAM_BASE = 0x81000800     # x3
DRAM_IMG_BASE = 0x81000700 # +dram image base (128 words)

class Prog:
    def __init__(self):
        self.items = []     # int, or tuple fixup
        self.labels = {}
    def pc(self): return 4 * len(self.items)
    def label(self, name):
        assert name not in self.labels, name
        self.labels[name] = len(self.items)
    def emit(self, w): self.items.append(w)
    def org(self, addr):
        assert addr >= self.pc() and addr % 4 == 0
        while self.pc() < addr: self.emit(NOP)
    # basic instructions
    def li(self, rd, v):
        v &= 0xffffffff
        hi = ((v + 0x800) >> 12) & 0xfffff
        self.emit(U(LUI, rd, hi)); self.emit(I(OPI, 0, rd, rd, v & 0xfff))
    def la(self, rd, label, delta=0):
        self.emit(('LAH', rd, label, delta)); self.emit(('LAL', rd, label, delta))
    def br(self, f3, rs1, rs2, label): self.emit(('B', f3, rs1, rs2, label))
    def jal(self, rd, label): self.emit(('J', rd, label))
    def jalr(self, rd, rs1, imm=0): self.emit(I(JALR, 0, rd, rs1, imm))
    def addi(self, rd, rs1, imm): self.emit(I(OPI, 0, rd, rs1, imm))
    def lw(self, rd, off, base): self.emit(I(LOAD, 2, rd, base, off))
    def sw(self, rs2, off, base): self.emit(S(STORE, 2, base, rs2, off))
    def csr(self, f3, rd, csr, rs1_or_imm): self.emit(I(SYSTEM, f3, rd, rs1_or_imm, csr))
    def mret(self): self.emit(0x30200073)
    def fmv_x_w(self, rd, fs): self.emit(R(OPFP, 0, 0x70, rd, fs, 0))
    def fmv_w_x(self, fd, rs): self.emit(R(OPFP, 0, 0x78, fd, rs, 0))
    def host_store(self, rs, epa, tmp):
        self.li(tmp, host_addr(epa)); self.sw(rs, 0, tmp)
    def finish(self, tmp=24):
        self.li(tmp, host_addr(FINISH_EPA)); self.sw(0, 0, tmp)
        self.jal(0, '__halt') if '__halt' in self.labels else None
    def words(self):
        out = []
        for i, it in enumerate(self.items):
            if isinstance(it, int):
                out.append(it & 0xffffffff); continue
            k = it[0]
            if k == 'B':
                off = 4 * self.labels[it[4]] - 4 * i
                assert -4096 <= off < 4096, off
                out.append(B(it[1], it[2], it[3], off))
            elif k == 'J':
                off = 4 * self.labels[it[2]] - 4 * i
                assert -(1 << 20) <= off < (1 << 20), off
                out.append(J(it[1], off))
            elif k in ('LAH', 'LAL'):
                v = (4 * self.labels[it[2]] + it[3]) & 0xffffffff
                if k == 'LAH': out.append(U(LUI, it[1], ((v + 0x800) >> 12) & 0xfffff))
                else: out.append(I(OPI, 0, it[1], it[1], v & 0xfff))
            else:
                raise ValueError(it)
        return out
    def write_hex(self, fn):
        with open(fn, 'w') as f:
            for w in self.words(): f.write('%08x\n' % w)

def write_words(fn, ws):
    with open(fn, 'w') as f:
        for w in ws: f.write('%08x\n' % (w & 0xffffffff))

# ---------------------------------------------------------------- random programs
SPECIAL_INT = [0, 1, 2, 0xffffffff, 0x80000000, 0x7fffffff, 0xfffffffe, 31, 32, 0x55555555, 0xaaaaaaaa, 0x100, 0xffff]
SPECIAL_FP = [0x00000000, 0x80000000, 0x3f800000, 0xbf800000, 0x7f800000, 0xff800000, 0x7fc00000, 0x7fa00000,
              0x00000001, 0x807fffff, 0x00800000, 0x7f7fffff, 0x40490fdb, 0x3eaaaaab, 0x4b000000, 0xcf000000,
              0x4f000000, 0x5f000000, 0x33800000, 0x3f000000, 0x3fc00000, 0xc0000000]

class Gen:
    """profile: 'fp' (everything), 'int' (no FP), 'irq' (interrupt safe: no reads of mstatus/mip/mepc)."""
    def __init__(self, seed, profile='fp', nsnip=120, far=False, vectors=False, nest=False, pairs=0):
        self.nest = nest
        self.pairs = pairs      # weight of the pair snippets below (0: none)
        self.r = random.Random(seed)
        self.profile = profile
        self.p = Prog()
        self.nsnip = nsnip
        self.far = far
        self.vectors = vectors
        cand = [1, 5] + list(range(6, 24))
        self.ipool = self.r.sample(cand, self.r.choice([4, 6, 8]))
        if self.r.random() < 0.7:
            for l in (1, 5):
                if l not in self.ipool and self.r.random() < 0.5: self.ipool.append(l)
        self.fpool = self.r.sample(range(32), self.r.choice([3, 5, 8]))
        self.icold = [x for x in cand if x not in self.ipool and x not in (1, 5)][:4]
        self.fcold = [f for f in range(32) if f not in self.fpool][:4]
        self.avoid = ()          # FP registers that fsrc and fdst must not pick (behind an FLW in a pair)
        self.force_dst = None    # the FP register that fdst must pick
        self.protected = set()
        self.uid = 0
        self.funcs = []     # (label, link)
        self.dmem = [self.r.getrandbits(32) for _ in range(1024)]
        self.dram = [self.r.getrandbits(32) for _ in range(128)]
        self.start_word = 0

    # helpers
    def new(self, pfx='L'):
        self.uid += 1
        return '%s%d' % (pfx, self.uid)
    def src(self):
        return self.r.choice(self.ipool + [0]) if self.r.random() < 0.9 else self.r.choice([2, 3, 4])
    def dst(self):
        c = [x for x in self.ipool if x not in self.protected]
        if self.r.random() < 0.06: return 0
        return self.r.choice(c)
    def fsrc(self):
        return self.r.choice([f for f in self.fpool if f not in self.avoid] if self.avoid else self.fpool)
    def fdst(self):
        if self.force_dst is not None: return self.force_dst
        return self.r.choice([f for f in self.fpool if f not in self.avoid] if self.avoid else self.fpool)
    def rm(self): return self.r.choice([0, 0, 1, 2, 3, 4, 7, 7])
    def off(self, align):
        return self.r.randrange(-128, 128, align)

    # ---- simple snippets (no control flow)
    def s_alu_rr(self):
        f3, f7 = self.r.choice([(0, 0), (0, 0x20), (1, 0), (2, 0), (3, 0), (4, 0), (5, 0), (5, 0x20), (6, 0), (7, 0)])
        self.p.emit(R(OP, f3, f7, self.dst(), self.src(), self.src()))
    def s_alu_imm(self):
        f3 = self.r.choice([0, 0, 2, 3, 4, 6, 7, 1, 5, 5])
        if f3 == 1: imm = self.r.randrange(32)
        elif f3 == 5: imm = self.r.randrange(32) | (0x400 if self.r.random() < 0.5 else 0)
        else: imm = self.r.randrange(-2048, 2048)
        self.p.emit(I(OPI, f3, self.dst(), self.src(), imm))
    def s_upper(self):
        self.p.emit(U(self.r.choice([LUI, AUIPC]), self.dst(), self.r.getrandbits(20)))
    def s_mul(self):
        self.p.emit(R(OP, 0, 1, self.dst(), self.src(), self.src()))
    def s_div(self):
        self.p.emit(R(OP, self.r.choice([4, 5, 6, 7]), 1, self.dst(), self.src(), self.src()))
    def s_special(self):
        d = self.dst()
        if d: self.p.li(d, self.r.choice(SPECIAL_INT))
        else: self.p.emit(NOP)
    def s_lload(self, base=2):
        f3 = self.r.choice([0, 1, 2, 2, 4, 5])
        al = {0: 1, 4: 1, 1: 2, 5: 2, 2: 4}[f3]
        self.p.emit(I(LOAD, f3, self.dst(), base, self.off(al)))
    def s_lstore(self, base=2):
        f3 = self.r.choice([0, 1, 2, 2])
        self.p.emit(S(STORE, f3, base, self.src(), self.off({0: 1, 1: 2, 2: 4}[f3])))
    def s_rload(self): self.s_lload(3)
    def s_rstore(self): self.s_lstore(3)
    def s_amo(self):
        self.p.addi(25, 3, self.off(4))
        f5 = self.r.choice([0x01, 0x08, 0x00])
        aqrl = self.r.choice([0, 0, 1, 2, 3])
        rd = self.dst() if self.r.random() < 0.8 else 0
        self.p.emit(R(AMO, 2, (f5 << 2) | aqrl, rd, 25, self.src()))
    def s_fence(self): self.p.emit(0x0000000f)
    def s_lr(self):
        self.p.addi(25, 2, self.off(4))
        self.p.emit(R(AMO, 2, 0x02 << 2, self.dst(), 25, 0))
    def s_csr(self):
        r = self.r
        k = r.random()
        if k < 0.25:
            self.p.csr(r.choice([5, 6, 7]), self.dst(), CSR_FFLAGS, r.randrange(32))
        elif k < 0.40:
            self.p.csr(5, self.dst(), CSR_FRM, r.randrange(5))
        elif k < 0.55:
            self.p.li(24, (r.randrange(5) << 5) | r.randrange(32))
            self.p.csr(1, self.dst(), CSR_FCSR, 24)
        elif k < 0.70:
            self.p.csr(2, self.dst(), r.choice([CSR_FFLAGS, CSR_FRM, CSR_FCSR]), 0)
        elif k < 0.80:
            self.p.li(24, r.randrange(1, 33))
            self.p.csr(1, self.dst(), CSR_CREDIT, 24)
        elif self.profile == 'irq':
            self.p.csr(2, self.dst(), CSR_CREDIT, 0)
        else:
            c = r.choice([CSR_MSTATUS, CSR_MIP, CSR_MEPC, CSR_MIE, CSR_BAR_PI])
            if c == CSR_MIE: self.p.csr(2, self.dst(), c, 0)
            else: self.p.csr(r.choice([1, 2, 3, 5, 6, 7]), self.dst(), c, self.src() if r.random() < 0.7 else r.randrange(32))
    # FP
    def s_fp_arith(self):
        f7 = self.r.choice([0x00, 0x04, 0x08])
        self.p.emit(R(OPFP, self.rm(), f7, self.fdst(), self.fsrc(), self.fsrc()))
    def s_fp_fma(self):
        op = self.r.choice([0x43, 0x47, 0x4b, 0x4f])
        self.p.emit((self.fsrc() << 27) | (self.fsrc() << 20) | (self.fsrc() << 15) | (self.rm() << 12) | (self.fdst() << 7) | op)
    def s_fp_misc(self):
        if self.r.random() < 0.6: self.p.emit(R(OPFP, self.r.choice([0, 1, 2]), 0x10, self.fdst(), self.fsrc(), self.fsrc()))
        else: self.p.emit(R(OPFP, self.r.choice([0, 1]), 0x14, self.fdst(), self.fsrc(), self.fsrc()))
    def s_fp_cmp(self):
        self.p.emit(R(OPFP, self.r.choice([0, 1, 2]), 0x50, self.dst(), self.fsrc(), self.fsrc()))
    def s_fp_cvt(self):
        k = self.r.randrange(6)
        if k == 0: self.p.emit(R(OPFP, self.rm(), 0x68, self.fdst(), self.src(), self.r.choice([0, 1])))   # fcvt.s.w[u]
        elif k == 1: self.p.emit(R(OPFP, self.rm(), 0x60, self.dst(), self.fsrc(), self.r.choice([0, 1]))) # fcvt.w[u].s
        elif k == 2: self.p.fmv_x_w(self.dst(), self.fsrc())
        elif k == 3: self.p.fmv_w_x(self.fdst(), self.src())
        elif k == 4: self.p.emit(R(OPFP, 1, 0x70, self.dst(), self.fsrc(), 0))                             # fclass
        else:
            self.p.li(24, self.r.choice(SPECIAL_FP)); self.p.fmv_w_x(self.fdst(), 24)
    def s_fdiv(self):
        if self.r.random() < 0.6: self.p.emit(R(OPFP, self.rm(), 0x0c, self.fdst(), self.fsrc(), self.fsrc()))
        else: self.p.emit(R(OPFP, self.rm(), 0x2c, self.fdst(), self.fsrc(), 0))
    def s_flw(self):  self.p.emit(I(LOADFP, 2, self.fdst(), self.r.choice([2, 2, 3]), self.off(4)))
    def s_fsw(self):  self.p.emit(S(STOREFP, 2, self.r.choice([2, 2, 3]), self.fsrc(), self.off(4)))

    # ---- pairs: an integer-side instruction directly followed by an FP-side instruction, which a
    # core that issues two instructions per cycle may issue together
    def int_side(self):
        r = self.r
        k = r.random()
        if k < 0.30: self.s_alu_imm()
        elif k < 0.50: self.s_alu_rr()
        elif k < 0.55: self.s_upper()
        elif k < 0.70: self.s_lload()
        elif k < 0.80: self.s_lstore()
        elif k < 0.90: self.s_rload()
        else: self.s_rstore()
    def fp_side(self, avoid=(), dst=None):
        # (avoid: FP registers that the instruction neither reads nor writes; dst: its destination)
        self.avoid, self.force_dst = avoid, dst
        self.r.choice([self.s_fp_arith, self.s_fp_arith, self.s_fp_fma, self.s_fp_misc])()
        self.avoid, self.force_dst = (), None
    def s_pair(self):
        self.int_side(); self.fp_side()
    def s_pair_run(self):
        # back-to-back pairs, as a scheduled FP loop body would have
        for _ in range(self.r.randrange(2, 7)): self.s_pair()
    def s_near_pair(self):
        # looks like a pair but must not be issued as one
        r = self.r
        k = r.randrange(8)
        if k == 0: self.s_mul(); self.fp_side()
        elif k == 1: self.s_div(); self.fp_side()
        elif k == 2: self.s_flw(); self.fp_side()
        elif k == 3: self.s_fsw(); self.s_fp_fma()     # (any other FP instruction pairs at level 3)
        elif k == 4: self.s_csr(); self.fp_side()
        elif k == 5: self.int_side(); self.s_fp_cvt()
        elif k == 6: self.int_side(); self.s_fdiv()
        else: self.int_side(); self.s_fp_cmp()
    def s_pair_chain(self):
        # FP results feeding the next pair's FP op (stalls and forwards on the FP side),
        # and loads feeding integer instructions (stalls on the integer side)
        r = self.r
        f = self.fdst()
        for _ in range(r.randrange(2, 5)):
            if r.random() < 0.5: self.s_lload()
            else: self.s_alu_imm()
            g = self.fdst()
            if r.random() < 0.3:
                op = r.choice([0x43, 0x47, 0x4b, 0x4f])
                self.p.emit((f << 27) | (self.fsrc() << 20) | (f << 15) | (self.rm() << 12) | (g << 7) | op)
            else:
                self.p.emit(R(OPFP, self.rm(), r.choice([0x00, 0x04, 0x08]), g, f, self.fsrc()))
            f = g
    def fp_use(self, f, avoid=()):
        # FP-side instruction that reads f in a chosen operand position (and does not touch avoid)
        self.avoid = avoid
        self.fp_use_(f)
        self.avoid = ()
    def fp_use_(self, f):
        r = self.r
        k = r.randrange(6)
        if k < 3:
            ops = [self.fsrc(), self.fsrc(), self.fsrc()]
            ops[k] = f
            op = r.choice([0x43, 0x47, 0x4b, 0x4f])
            self.p.emit((ops[2] << 27) | (ops[1] << 20) | (ops[0] << 15) | (self.rm() << 12) | (self.fdst() << 7) | op)
        else:
            a, b = (f, self.fsrc()) if k == 3 else ((self.fsrc(), f) if k == 4 else (f, f))
            if r.random() < 0.7: self.p.emit(R(OPFP, self.rm(), r.choice([0x00, 0x04, 0x08]), self.fdst(), a, b))
            else: self.p.emit(R(OPFP, r.choice([0, 1, 2]), 0x10, self.fdst(), a, b))
    def s_produce_use(self):
        # an FP register is produced (FLW, FP op alone or in a pair, int-to-FP, FDIV), and a pair
        # reads it 0 to 3 instructions later: every stall and forward distance of the FP side
        r = self.r
        f = self.fdst()
        k = r.randrange(8)
        if k < 3: self.p.emit(I(LOADFP, 2, f, r.choice([2, 2, 2, 3]), self.off(4)))
        elif k < 5: self.p.emit(R(OPFP, self.rm(), r.choice([0x00, 0x04, 0x08]), f, self.fsrc(), self.fsrc()))
        elif k == 5: self.int_side(); self.p.emit(R(OPFP, self.rm(), r.choice([0x00, 0x04, 0x08]), f, self.fsrc(), self.fsrc()))
        elif k == 6: self.p.fmv_w_x(f, self.src())
        else: self.p.emit(R(OPFP, self.rm(), 0x0c, f, self.fsrc(), self.fsrc()))
        for _ in range(r.randrange(0, 4)):
            r.choice([self.s_alu_imm, self.s_alu_rr, self.s_lload, self.s_lstore])()
        self.int_side()
        self.fp_use(f)
    # ---- FLW pairs: an FLW directly followed by an FP-side instruction that neither reads nor
    # writes the register that the FLW loads. A core with dual issue for FLW issues the two
    # together, and they write the FP regfile in the same cycle.
    def fother(self, *avoid):
        return self.r.choice([f for f in self.fpool if f not in avoid])
    def flw(self, f, base=None):
        self.p.emit(I(LOADFP, 2, f, base if base is not None else self.r.choice([2, 2, 2, 3]), self.off(4)))
    def fp_free(self, f):
        # FP-side instruction that does not touch f
        self.fp_side(avoid=(f,))
    def fp_reads(self, g, f):
        # FP-side instruction that reads g in one operand position and does not touch f
        self.fp_use(g, avoid=(f,))
    def s_flw_pair(self):
        f = self.fdst()
        self.flw(f); self.fp_free(f)
    def s_flw_pair_run(self):
        # back-to-back FLW pairs, as a scheduled loop body would have; an FP instruction may
        # read what one of the last three FLWs loaded
        r = self.r
        loaded = []
        for _ in range(r.randrange(2, 7)):
            f = self.fdst()
            self.flw(f)
            c = [x for x in loaded[-3:] if x != f]
            if c and r.random() < 0.6: self.fp_reads(r.choice(c), f)
            else: self.fp_free(f)
            loaded.append(f)
    def s_flw_near(self):
        # looks like an FLW pair, but the FP instruction reads or writes what the FLW loads
        f = self.fdst()
        self.flw(f)
        if self.r.random() < 0.7: self.fp_use(f)
        else: self.fp_side(dst=f)
    def s_flw_waw(self):
        # a slow write to f (FDIV, or a load from the DRAM) is on its way when an FLW pair loads
        # f again: the FLW has to wait for it
        r = self.r
        f = self.fdst()
        if r.random() < 0.5: self.p.emit(R(OPFP, self.rm(), 0x0c, f, self.fsrc(), self.fsrc()))
        else: self.flw(f, 3)
        for _ in range(r.randrange(0, 3)): r.choice([self.s_alu_imm, self.s_alu_rr, self.s_lstore])()
        self.flw(f)
        self.fp_free(f)
    def s_flw_pair_use(self):
        # an FLW pair, and 0 to 3 instructions later something that needs what one of the two
        # wrote: an FP instruction (forwarded from either write port), an FSW (never forwarded),
        # or another write to that register
        r = self.r
        f = self.fdst()
        g = self.fother(f)
        self.flw(f)
        self.p.emit(R(OPFP, self.rm(), r.choice([0x00, 0x04, 0x08]), g, self.fother(f), self.fother(f)))
        if r.random() < 0.25:
            # reads both at once
            self.p.emit(R(OPFP, self.rm(), 0x00, self.fdst(), f, g))
            return
        for _ in range(r.randrange(0, 4)): r.choice([self.s_alu_imm, self.s_alu_rr, self.s_lload, self.s_lstore])()
        x = r.choice([f, g])
        k = r.randrange(6)
        if k == 0: self.fp_use(x)
        elif k == 1: self.int_side(); self.fp_use(x)
        elif k == 2:
            h = self.fother(x)
            self.flw(h); self.fp_reads(x, h)
        elif k == 3: self.p.emit(S(STOREFP, 2, 2, x, self.off(4)))
        elif k == 4: self.p.emit(R(OPFP, self.rm(), r.choice([0x00, 0x04, 0x08]), x, self.fsrc(), self.fsrc()))
        else: self.flw(x); self.fp_free(x)

    # ---- FSW pairs: an FSW directly followed by an FP-side instruction that is not an FMA. A core
    # with dual issue for FSW (level 3) issues the two together; the FSW reads what it stores
    # through the third read port of the FP regfile, and waits for it on the integer side.
    def fsw(self, f, base=None):
        self.p.emit(S(STOREFP, 2, base if base is not None else self.r.choice([2, 2, 2, 3]), f, self.off(4)))
    def fp_side_nf(self, avoid=(), dst=None):
        # an FP-side instruction that is not an FMA
        self.avoid, self.force_dst = avoid, dst
        self.r.choice([self.s_fp_arith, self.s_fp_arith, self.s_fp_misc])()
        self.avoid, self.force_dst = (), None
    def fp_use_nf(self, f):
        # an FP-side instruction that is not an FMA and reads f
        r = self.r
        a, b = r.choice([(f, self.fsrc()), (self.fsrc(), f), (f, f)])
        if r.random() < 0.7: self.p.emit(R(OPFP, self.rm(), r.choice([0x00, 0x04, 0x08]), self.fdst(), a, b))
        else: self.p.emit(R(OPFP, r.choice([0, 1, 2]), 0x10, self.fdst(), a, b))
    def s_fsw_pair(self):
        self.fsw(self.fsrc()); self.fp_side_nf()
    def s_fsw_pair_run(self):
        # back-to-back FSW pairs, as the end of a scheduled loop body would have: each FSW stores
        # what the FP instruction of one of the three pairs before computed
        r = self.r
        made = [self.fsrc()]
        for _ in range(r.randrange(2, 7)):
            self.fsw(r.choice(made[-3:]))
            g = self.fdst()
            self.p.emit(R(OPFP, self.rm(), r.choice([0x00, 0x04, 0x08]), g, self.fsrc(), self.fsrc()))
            made.append(g)
    def s_fsw_war(self):
        # the FP instruction of an FSW pair writes what the FSW stores
        f = self.fsrc()
        self.fsw(f); self.fp_side_nf(dst=f)
    def s_fsw_produce(self):
        # what an FSW pair stores is written 0 to 3 instructions before, by an FLW from DMEM or
        # the DRAM, an FP instruction (alone or in a pair), an FDIV or a move from an integer
        # register: the FSW has to wait for it, and its FP instruction with it
        r = self.r
        f = self.fdst()
        k = r.randrange(7)
        if k < 2: self.flw(f, 2)
        elif k == 2: self.flw(f, 3)
        elif k == 3: self.p.emit(R(OPFP, self.rm(), r.choice([0x00, 0x04, 0x08]), f, self.fsrc(), self.fsrc()))
        elif k == 4: self.int_side(); self.p.emit(R(OPFP, self.rm(), r.choice([0x00, 0x04, 0x08]), f, self.fsrc(), self.fsrc()))
        elif k == 5: self.p.emit(R(OPFP, self.rm(), 0x0c, f, self.fsrc(), self.fsrc()))
        else: self.p.fmv_w_x(f, self.src())
        for _ in range(r.choice([0, 0, 1, 2, 3])):
            r.choice([self.s_alu_imm, self.s_alu_rr, self.s_lload, self.s_lstore])()
        self.fsw(f)
        if r.random() < 0.3: self.fp_use_nf(f)       # reads it too
        else: self.fp_side_nf()
    def s_fsw_alone(self):
        # the FSW of a pair can go and its FP instruction waits (for an FP result just computed,
        # an FDIV or a load from the DRAM): the FSW leaves ID by itself
        r = self.r
        g = self.fdst()
        k = r.randrange(3)
        if k == 0: self.p.emit(R(OPFP, self.rm(), r.choice([0x00, 0x04, 0x08]), g, self.fsrc(), self.fsrc()))
        elif k == 1: self.p.emit(R(OPFP, self.rm(), 0x0c, g, self.fsrc(), self.fsrc()))
        else: self.flw(g, 3)
        self.fsw(self.fother(g)); self.fp_use_nf(g)

    # ---- pointer bumps (level 4): an FLW or FSW, and right behind it an ADDI on the same base
    # register. A core with dual issue for them issues the two together, as one entry in EXE.
    # The pointer is x25 (the scratch register of the AMO, LR and jump snippets), set up within
    # the windows around x2 (DMEM) and x3 (DRAM), and kept there: at most 96 bytes away, so that
    # an offset of 24 more reaches no further than the other snippets do.
    def bump_setup(self):
        at = self.r.randrange(-64, 64, 4)
        self.p.addi(25, self.r.choice([2, 2, 3]), at)
        return at
    def bump_mem(self, f=None, store=None):
        # an FLW or FSW off x25; returns the FP register it loads or stores
        r = self.r
        k = r.randrange(-24, 28, 4)
        if store is None: store = r.random() < 0.4
        f = f if f is not None else (self.fsrc() if store else self.fdst())
        if store: self.p.emit(S(STOREFP, 2, 25, f, k))
        else: self.p.emit(I(LOADFP, 2, f, 25, k))
        return f
    def bump_addi(self, at, rd=25):
        # the ADDI behind it: bumps x25 (returns where it points now), or writes rd from it
        r = self.r
        if rd == 25:
            step = r.choice([4, 8, 16, -4, -8, 12])
            if not -96 <= at + step <= 96: step = -step
            self.p.emit(I(OPI, 0, 25, 25, step))
            return at + step
        self.p.emit(I(OPI, 0, rd, 25, r.randrange(-2048, 2048)))
        return at
    def s_bump_run(self):
        # pointer bumps back to back, as a scheduled loop body would have, sometimes with FP
        # instructions between them
        r = self.r
        at = self.bump_setup()
        for _ in range(r.randrange(2, 7)):
            self.bump_mem()
            at = self.bump_addi(at)
            if r.random() < 0.4: r.choice([self.s_fp_arith, self.s_fp_fma, self.s_pair])()
    def s_bump_rd(self):
        # the ADDI writes another register (or x0), which is read 0 to 3 instructions later
        r = self.r
        at = self.bump_setup()
        d = self.dst()
        self.bump_mem()
        self.bump_addi(at, d)
        for _ in range(r.choice([0, 0, 1, 2, 3])): r.choice([self.s_alu_imm, self.s_lload, self.s_fp_arith])()
        k = r.randrange(4)
        if k == 0: self.p.emit(R(OP, 0, 0, self.dst(), d, self.src()))
        elif k == 1: self.p.emit(R(OP, 0, 0, self.dst(), self.src(), d))
        elif k == 2: self.p.emit(S(STORE, 2, 2, d, self.off(4)))
        else: self.p.fmv_w_x(self.fdst(), d)
    def s_bump_use(self):
        # right behind a pointer bump, or 1 to 3 instructions later, x25 is the base of a load or
        # store (its new value is forwarded), or the FLW's register is read
        r = self.r
        at = self.bump_setup()
        f = self.bump_mem()
        at = self.bump_addi(at)
        for _ in range(r.choice([0, 0, 1, 2, 3])): r.choice([self.s_alu_imm, self.s_fp_arith])()
        k = r.randrange(4)
        if k == 0: self.p.emit(I(LOAD, 2, self.dst(), 25, r.randrange(-24, 28, 4)))
        elif k == 1: self.bump_mem(); self.bump_addi(at)
        elif k == 2: self.p.emit(R(OP, 0, 0, self.dst(), 25, self.src()))
        else: self.fp_use(f)
    def s_bump_wait(self):
        # a pointer bump that waits: for a load from the DRAM to the ADDI's register, for an FDIV or
        # a load from the DRAM to the FLW's register, for what the FSW stores (an FPU result, an
        # FLW from DMEM or the DRAM), or for x25 itself (a load from DMEM); or two bumps in a row
        r = self.r
        at = self.bump_setup()
        k = r.randrange(5)
        if k == 0:
            d = self.dst()
            self.p.emit(I(LOAD, 2, d, 3, self.off(4)))
            self.bump_mem(); self.bump_addi(at, d)
        elif k == 1:
            f = self.fdst()
            if r.random() < 0.5: self.p.emit(R(OPFP, self.rm(), 0x0c, f, self.fsrc(), self.fsrc()))
            else: self.flw(f, 3)
            self.bump_mem(f, False); self.bump_addi(at)
        elif k == 2:
            f = self.fdst()
            kk = r.randrange(3)
            if kk == 0: self.p.emit(R(OPFP, self.rm(), r.choice([0x00, 0x04, 0x08]), f, self.fsrc(), self.fsrc()))
            else: self.flw(f, 2 if kk == 1 else 3)
            self.bump_mem(f, True); self.bump_addi(at)
        elif k == 3:
            # x25 loaded from DMEM right before: the pair waits for the load
            o = self.off(4)
            self.p.addi(24, 2, at)
            self.p.emit(S(STORE, 2, 2, 24, o))
            self.p.emit(I(LOAD, 2, 25, 2, o))
            self.bump_mem(); self.bump_addi(at)
        else:
            self.bump_mem(); self.bump_addi(at)
            self.bump_mem(); self.bump_addi(at)
    def s_bump_near(self):
        # looks like a pointer bump but is not one: the ADDI adds to another register, or the ADDI
        # comes first
        r = self.r
        at = self.bump_setup()
        if r.random() < 0.5:
            self.bump_mem()
            self.p.emit(I(OPI, 0, self.dst(), self.src(), r.randrange(-2048, 2048)))
        else:
            self.p.emit(I(OPI, 0, 25, 25, 4))
            self.bump_mem()

    def s_trace_toggle(self):
        # turn the trace interrupt on or off right before a pair
        self.p.emit(U(LUI, 24, 0x20))
        self.p.csr(self.r.choice([2, 3]), 0, CSR_MIE, 24)
        self.s_pair()
        if self.r.random() < 0.4:
            # and sometimes right before an FLW pair as well
            self.p.csr(self.r.choice([2, 3]), 0, CSR_MIE, 24)
            self.s_flw_pair()

    # bursts: remote loads into registers nobody reads soon, then a stream of work that keeps
    # the write-back slots busy, so that responses pile up in the return fifo (forced write-back)
    def s_cold_burst(self):
        r = self.r
        fp = self.profile != 'int' and r.random() < 0.5
        for _ in range(r.randrange(2, 5)):
            if fp and r.random() < 0.7: self.p.emit(I(LOADFP, 2, r.choice(self.fcold), 3, self.off(4)))
            else:
                f3 = r.choice([0, 1, 2, 2, 4, 5])
                self.p.emit(I(LOAD, f3, r.choice(self.icold), 3, self.off({0: 1, 4: 1, 1: 2, 5: 2, 2: 4}[f3])))
        for _ in range(r.randrange(4, 14)):
            k = r.random()
            if fp and self.pairs and k < 0.3:
                self.s_pair()
                if r.random() < 0.5: self.s_flw_pair()
            elif fp and k < 0.6: r.choice([self.s_fp_arith, self.s_fp_fma, self.s_fp_misc, self.s_flw])()
            elif k < 0.85: r.choice([self.s_alu_rr, self.s_alu_imm, self.s_mul, self.s_lload])()
            else: r.choice([self.s_lstore, self.s_fence if r.random() < 0.1 else self.s_alu_rr])()

    def simple_table(self):
        t = [(self.s_alu_rr, 14), (self.s_alu_imm, 12), (self.s_upper, 2), (self.s_mul, 5), (self.s_div, 3),
             (self.s_special, 2), (self.s_lload, 9), (self.s_lstore, 7), (self.s_rload, 7), (self.s_rstore, 5),
             (self.s_amo, 3), (self.s_fence, 1), (self.s_lr, 1), (self.s_csr, 3), (self.s_cold_burst, 4)]
        if self.profile != 'int':
            t += [(self.s_fp_arith, 9), (self.s_fp_fma, 4), (self.s_fp_misc, 4), (self.s_fp_cmp, 3), (self.s_fp_cvt, 6),
                  (self.s_fdiv, 2), (self.s_flw, 5), (self.s_fsw, 4)]
            if self.pairs:
                w = self.pairs
                t += [(self.s_pair, 4 * w), (self.s_pair_run, w), (self.s_near_pair, w), (self.s_pair_chain, w),
                      (self.s_produce_use, 2 * w)]
                # not with nested interrupts: their handler keeps a stack in x29, the trace handler a count
                if self.vectors and not self.nest: t += [(self.s_trace_toggle, max(1, w // 2))]
        return t
    def flw_table(self):
        w = self.pairs
        return [(self.s_flw_pair, 3 * w), (self.s_flw_pair_run, w), (self.s_flw_near, w), (self.s_flw_waw, w),
                (self.s_flw_pair_use, 2 * w)]
    def fsw_table(self):
        w = self.pairs
        return [(self.s_fsw_pair, 2 * w), (self.s_fsw_pair_run, w), (self.s_fsw_war, w), (self.s_fsw_produce, 3 * w),
                (self.s_fsw_alone, w)]
    def bump_table(self):
        w = self.pairs
        return [(self.s_bump_run, 3 * w), (self.s_bump_rd, w), (self.s_bump_use, 2 * w), (self.s_bump_wait, 2 * w),
                (self.s_bump_near, w)]
    def simple(self):
        t = self.simple_table()
        f = self.r.choices([x[0] for x in t], weights=[x[1] for x in t])[0]
        f()
        # FLW and FSW pairs and pointer bumps come beside the other snippets, as often as if they
        # were in the table, so that they take nothing from the integer;FP pairs
        if self.profile != 'int' and self.pairs:
            for ft in (self.flw_table(), self.fsw_table(), self.bump_table()):
                fw = sum(x[1] for x in ft)
                if self.r.random() < fw / (fw + sum(x[1] for x in t)):
                    self.r.choices([x[0] for x in ft], weights=[x[1] for x in ft])[0]()

    # ---- control snippets
    def c_branch(self, i):
        tgt = 'S%d' % min(self.nsnip, i + 1 + self.r.randrange(1, 5))
        self.p.br(self.r.choice([0, 1, 4, 5, 6, 7]), self.src(), self.src(), tgt)
    def c_jal(self, i):
        tgt = 'S%d' % min(self.nsnip, i + 1 + self.r.randrange(1, 4))
        rd = self.r.choice([0, 0, 1, 5, self.dst()])
        if rd in self.protected: rd = 0
        self.p.jal(rd, tgt)
    def c_jalr(self, i):
        tgt = 'S%d' % min(self.nsnip, i + 1 + self.r.randrange(1, 4))
        d = self.r.choice([0, 4, -8, 16, 2044, -2048])
        self.p.la(25, tgt, -d)
        rd = self.r.choice([0, 0, 1, 5, self.dst()])
        if rd in self.protected: rd = 0
        self.p.jalr(rd, 25, d)
    def c_into_pair(self):
        # a forward branch or jump whose target is the FP half of a pair, and sometimes another one
        # into an FLW pair
        self.into_pair(False)
        if self.profile != 'int' and self.r.random() < 0.3: self.into_pair(True)
    def into_pair(self, flw):
        mid = self.new('MID')
        if self.r.random() < 0.5: self.p.br(self.r.choice([0, 1, 4, 5, 6, 7]), self.src(), self.src(), mid)
        else: self.p.jal(0, mid)
        for _ in range(self.r.randrange(0, 4)): self.simple()
        if flw:
            f = self.fdst()
            self.flw(f)
            self.p.label(mid)
            self.fp_free(f)
        else:
            self.int_side()
            self.p.label(mid)
            self.fp_side()
    def c_loop(self):
        cnt = self.r.choice([26, 27])
        top = self.new('LP'); skip = self.new('LS')
        self.p.addi(cnt, 0, self.r.randrange(1, 6))
        self.p.label(top)
        n = self.r.randrange(1, 7)
        k = self.r.randrange(n) if self.r.random() < 0.5 else -1
        for j in range(n):
            if j == k: self.p.br(self.r.choice([0, 1, 4, 5, 6, 7]), self.src(), self.src(), skip)
            self.simple()
        self.p.label(skip)
        self.p.addi(cnt, cnt, -1)
        self.p.br(1, cnt, 0, top)
    def c_call(self):
        if not self.funcs:
            self.simple(); return
        name, link = self.r.choice(self.funcs)
        self.p.jal(link, name)
    def gen_func(self, name, link):
        self.p.label(name)
        self.protected.add(link)
        for _ in range(self.r.randrange(1, 8)): self.simple()
        self.protected.discard(link)
        self.p.jalr(0, link, 0)

    # ---- whole program
    def build(self):
        p, r = self.p, self.r
        if self.vectors:
            p.jal(0, '__rirq'); p.jal(0, '__tirq')
            # remote interrupt handler: clear mip.remote, count in x31
            p.label('__rirq'); p.emit(U(LUI, 30, 0x10)); p.csr(3, 0, CSR_MIP, 30)
            if self.nest:
                # nesting handler: save mepc on a DMEM stack (x29), re-enable interrupts, restore, return
                p.addi(29, 29, -4); p.csr(2, 28, CSR_MEPC, 0); p.sw(28, 0, 29)
                p.csr(6, 0, CSR_MSTATUS, 8)
                p.addi(31, 31, 1); p.emit(NOP); p.emit(NOP)
                p.csr(7, 0, CSR_MSTATUS, 8)
                p.lw(28, 0, 29); p.csr(1, 0, CSR_MEPC, 28); p.addi(29, 29, 4)
            else:
                p.addi(31, 31, 1)
            p.mret()
            # trace interrupt handler: clear mip.trace, count in x29
            p.label('__tirq'); p.emit(U(LUI, 30, 0x20)); p.csr(3, 0, CSR_MIP, 30); p.addi(29, 29, 1); p.mret()
        else:
            p.jal(0, '__start')
        # function definitions (near)
        nf = r.randrange(0, 4)
        for k in range(nf):
            nm = 'F%d' % k; link = r.choice([1, 5])
            self.funcs.append((nm, link))
            if not (self.far and k == 0):
                self.gen_func(nm, link)
        p.label('__start')
        self.start_word = p.labels['__start']
        # init
        p.li(2, DMEM_BASE); p.li(3, DRAM_BASE); p.li(4, HOST)
        # Random CSR register operands can name x28 and x30, too.
        p.addi(28, 0, 0); p.addi(30, 0, 0)
        p.addi(29, 0, 0x400 if self.nest else 0); p.addi(31, 0, 0)
        for x in [1] + list(range(5, 28)):
            v = r.choice(SPECIAL_INT) if r.random() < 0.3 else r.getrandbits(32)
            p.li(x, v)
        for f in range(32):
            v = r.choice(SPECIAL_FP) if r.random() < 0.5 else r.getrandbits(32)
            p.li(24, v); p.fmv_w_x(f, 24)
        if self.vectors:
            # interrupt enables come from DMEM word 0 so that one binary serves all interrupt variants
            p.label('__irq_enable')
            p.lw(30, -2048, 2)
            p.csr(1, 0, CSR_MIE, 30)
            p.csr(6, 0, CSR_MSTATUS, 8)
        # body
        for i in range(self.nsnip):
            p.label('S%d' % i)
            k = r.random()
            if k < 0.08: self.c_branch(i)
            elif k < 0.10: self.c_jal(i)
            elif k < 0.12: self.c_jalr(i)
            elif k < 0.15: self.c_loop()
            elif k < 0.18: self.c_call()
            elif self.pairs and k < 0.21: self.c_into_pair()
            else: self.simple()
        p.label('S%d' % self.nsnip)
        if self.vectors:
            p.label('__irq_disable')
            p.csr(7, 0, CSR_MSTATUS, 8)
        self.dump()
        if self.far and self.funcs:
            # far function at an address with the same icache index as early code
            p.org(((p.pc() + 0xfff) & ~0xfff) + 0x40)
            self.gen_func(self.funcs[0][0], self.funcs[0][1])
        return p

    def dump(self):
        p = self.p
        # wait for outstanding remote work, then dump through x25 (moving base) and x24 (temp)
        p.emit(0x0000000f)
        for x in [1] + list(range(5, 28)):
            p.sw(x, 0x400 + 4 * x, 4)                       # epa 0x100+x
        p.li(25, host_addr(0x140))
        for f in range(32):
            p.fmv_x_w(24, f); p.sw(24, 4 * f, 25)           # epa 0x140+f
        p.csr(2, 24, CSR_FCSR, 0); p.sw(24, 4 * 32, 25)     # epa 0x160
        p.li(25, host_addr(0x200))
        for k in range(64):
            p.lw(24, -128 + 4 * k, 2); p.sw(24, 4 * k, 25)  # epa 0x200+k
        p.li(25, host_addr(0x300))
        for k in range(64):
            p.lw(24, -128 + 4 * k, 3); p.sw(24, 4 * k, 25)  # epa 0x300+k
        if self.vectors:
            p.li(25, host_addr(0x1f0))
            p.sw(29, 0, 25); p.sw(31, 4, 25)                # epa 0x1f0: trace interrupts, 0x1f1: remote interrupts
        p.li(24, host_addr(FINISH_EPA)); p.sw(0, 0, 24)
        p.label('__halt'); p.jal(0, '__halt')

def generate(seed, outdir, profile='fp', nsnip=120, far=False, vectors=False, nest=False, pairs=0):
    g = Gen(seed, profile, nsnip, far, vectors, nest, pairs)
    p = g.build()
    p.write_hex('%s/prog.hex' % outdir)
    write_words('%s/dmem.hex' % outdir, g.dmem)
    write_words('%s/dram.hex' % outdir, g.dram)
    return g

if __name__ == '__main__':
    seed = int(sys.argv[1]); out = sys.argv[2]
    prof = sys.argv[3] if len(sys.argv) > 3 else 'fp'
    g = generate(seed, out, prof)
    print('words', len(g.p.items), 'start', g.start_word)
