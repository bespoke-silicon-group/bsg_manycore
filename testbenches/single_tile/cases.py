#!/usr/bin/env python3
"""Directed cases for the single-tile testbench.

427 small programs. Each runs a stream of "integer instruction, then FP instruction"
sequences (addi x10,x10,1; fadd.s f1,f1,f2) in a situation that random programs rarely reach:
  irq-72 .. irq-199   a remote interrupt arrives in each of 128 consecutive cycles of the
                      stream; exactly one is taken and mret returns to the recorded mepc
  trace-0 .. trace-3  the trace interrupt is enabled by a CSR instruction that waits for a
                      slow remote load; the stream starts at each place in an icache line
  stress-N            credit limit 1, heavy back-pressure, remote loads and stores, FDIV,
                      fflags, at response latency N
  dense-cold          empty icache with slow, bursty refills
  live-line           the host rewrites a line of code while the core runs; then it is executed
  freeze-N            the tile is frozen for 40 cycles from cycle N of the stream
  first-dram, first-dmem
                      the FP instruction of each pair waits for an FP load, and the integer
                      instruction in front of it is a load that the next instruction needs
                      (flw f8; lw x10; fadd.s f1,f1,f8; add x11,x11,x10), with the data in the
                      DRAM or in DMEM. The lw must not wait for the fadd.s: with dual issue
                      on, these two programs may not take more cycles than with it off
  flw-..., flwr-...   the situations above with a stream of "FLW, then FP instruction": each FLW
                      loads another value into f2 or f3 in turn, and the fadd.s behind it adds
                      what the FLW before loaded. The values are in DMEM (flw) or in the DRAM
                      (flwr)
  first-flw-dram, first-flw-dmem
                      like first-dram and first-dmem, with an FLW as the first of the pair
                      (flw f8; flw f9; fadd.s f1,f1,f8; fadd.s f4,f4,f9)
  first-flw-mixed     FLW pairs whose FP instruction uses the FLW of the pair before, with two
                      loads from DMEM and two from the DRAM in turn: a load that comes back
                      from the DRAM must not wait for the FPU to be idle
  flw-together        64 FLW pairs whose FP instruction adds what the FLW of three pairs before
                      loaded: nothing waits, and at level 2 nearly all must leave ID together
  fdiv-wait           an FDIV whose result is ready while the FPU has a result in every cycle,
                      and a load that comes back from the DRAM in that time. With one write
                      port (level 1) the FDIV waits; at level 2 it is written beside an FPU
                      result, and fcsr takes the OR of the two results' flags. Its inexact flag
                      is the only flag of the program and must not be lost
  fdiv-flags          an FMUL that overflows and an FDIV by zero, back to back: at level 2 the
                      FDIV result is written beside the FMUL's, and fflags must then hold both
                      sets of flags (0x0d) and read as zero once it is cleared
  forced-flwbusy-N    eight FLWs from the DRAM, then sixteen from DMEM back to back, at response
                      latency N (1 to 19): the responses come back while the FLWs from DMEM keep
                      the first write port busy, and are forced in. An FLW in MEM must wait while
                      a forced response is put into FLW_WB; every run must have both
  fsw-..., fswr-...   the situations of the first cases with a stream of "FSW, then FP
                      instruction": each FSW stores the sum in f1, and the fadd.s behind it adds
                      to f1, so that it writes what its FSW stores and the next FSW waits for it.
                      The stores go to DMEM (fsw) or to the DRAM (fswr); two of the stored values
                      are loaded back at the end and must be what was stored
  fsw-flw-dmem, fsw-flw-dram
                      FSW pairs right behind an FLW of what the FSW stores, from DMEM or from the
                      DRAM: the FSW waits for the FLW in EXE, or for the load on the FP
                      scoreboard. Two stored values are loaded back and checked
  first-fsw-dram, first-fsw-dmem
                      FSW pairs whose FP instruction waits for an FLW right before them and whose
                      FSW does not: at level 3 the FSW goes first, and dual issue may not take
                      more cycles than off
  fsw-together        64 FSW pairs in which nothing waits: at level 3 nearly all must leave ID
                      together
  bump-..., bumpr-..., bumpw-...
                      the situations of the first cases with a stream of pointer bumps: an FLW
                      off x26 and the ADDI that adds 4 to x26, then an fadd.s of what the bump
                      before loaded. The FLWs load from DMEM (bump) or the DRAM (bumpr); in bumpw
                      an FSW stores the sum in f1 instead, and two stored values are loaded back
  first-bump-dmem, first-bump-dram
                      64 pointer bumps back to back, each FLW off the pointer that the ADDI
                      before it bumped: with dual issue on, they may not take more cycles than
                      off, and from DMEM they must save 48 or more at level 4
  bump-waw-int, bump-waw-fp
                      pointer bumps whose ADDI writes a register that a load from the DRAM is on
                      its way to, or whose FLW loads a register that an FDIV or a load from the
                      DRAM is on its way to: the pair waits, and the bump's value stays
Every run must end cleanly (as in run.py) and leave the expected value in f1, and all
simulators given must leave the same final state. With --ref, that simulator must also print
exactly what this tree prints. With --on (this tree with dual issue on, once per level),
pairs must have been issued; where an FLW can be the first of a pair (level 2), nearly all
FLWs of the flw and flwr streams must have been, where an FSW can (level 3), nearly all
FSWs of the fsw and fswr streams, and where a pointer bump can (level 4), nearly all
bumps of the bump streams.

usage: cases.py [--sim SIM] [--ref SIM] [--on SIM ...] [--case TAG ...] [--jobs N]
Files are written to $BUILD/cases (default build/cases). The exit status is 1 on any finding.
"""
import argparse, os, re, struct, sys
from multiprocessing import Pool
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import rv
from run import BUILD, run_sim, digest, printed, first_diff

def f32(x): return struct.unpack('<f', struct.pack('<f', x))[0]
def f32_bits(x): return struct.unpack('<I', struct.pack('<f', x))[0]
def flw_value(n): return float(n % 32 + 1)       # what the FLW of pair n loads
FLW_WORD = {'flw': 512, 'flwr': 32}              # where the 32 values are: DMEM word (x2 points to word 512), DRAM word
FSW_WORD = {'fsw': 544, 'fswr': 64}              # where the FSW streams store: DMEM word, DRAM word
FSW_BASE = {'fsw': 2, 'fswr': 3}                 # and the base register (x2 is DMEM word 512, x3 DRAM word 0)
# the pointer bump streams: x26 walks a table of 64 values (two copies of the 32): from DMEM word 512 or
# DRAM word 32; the stores of bumpw go to DMEM words 576 and up
BUMP_TABLE = {'bump': (2, 0), 'bumpr': (3, 32), 'bumpw': (2, 64)}

def program(kind, offset=0, style='int'):
    p = rv.Prog()
    p.jal(0, 'remote')
    p.jal(0, 'trace')
    # the two handlers: clear the pending bit, count in x31 (remote) or x29 (trace)
    p.label('remote'); p.li(30, 0x10000); p.csr(3, 0, rv.CSR_MIP, 30); p.addi(31, 31, 1); p.mret()
    p.label('trace');  p.li(30, 0x20000); p.csr(3, 0, rv.CSR_MIP, 30); p.addi(29, 29, 1); p.mret()
    p.label('start')
    start = len(p.items)
    for x in range(1, 32): p.addi(x, 0, 0)
    p.li(2, rv.DMEM_BASE); p.li(3, rv.DRAM_BASE); p.li(4, rv.HOST); p.li(24, 0x3f800000)
    for f in range(32): p.fmv_w_x(f, 24)      # every FP register is 1.0
    p.li(20, 1); p.csr(1, 0, rv.CSR_CREDIT, 20)
    if style in BUMP_TABLE:
        base, word = BUMP_TABLE[style]
        p.addi(26, base, 4 * word)
    def align(off=0):
        while len(p.items) % 4 != off: p.emit(rv.NOP)
    npairs = [0]
    def pair():
        n = npairs[0]
        npairs[0] += 1
        if style == 'int':
            p.addi(10, 10, 1)
            p.emit(rv.R(rv.OPFP, 0, 0, 1, 1, 2))   # fadd.s f1, f1, f2
        elif style in BUMP_TABLE:
            if style == 'bumpw':
                # fsw f1, the sum so far; addi x26, x26, 4; fadd.s f1, f1, f2
                p.emit(rv.S(rv.STOREFP, 2, 26, 1, 0)); p.emit(rv.I(rv.OPI, 0, 26, 26, 4))
                p.emit(rv.R(rv.OPFP, 0, 0, 1, 1, 2)); p.emit(rv.NOP)
            else:
                # flw f3 or f2 in turn, off x26; addi x26, x26, 4; fadd.s f1, f1, <the one loaded before>
                load, add = (3, 2) if n % 2 == 0 else (2, 3)
                p.emit(rv.I(rv.LOADFP, 2, load, 26, 0)); p.emit(rv.I(rv.OPI, 0, 26, 26, 4))
                p.emit(rv.R(rv.OPFP, 0, 0, 1, 1, add)); p.emit(rv.NOP)
        elif style in FSW_WORD:
            # fsw f1, the sum so far; fadd.s f1, f1, f2, which writes what the FSW stores
            word = FSW_WORD[style] + n % 32 - (512 if style == 'fsw' else 0)
            p.emit(rv.S(rv.STOREFP, 2, FSW_BASE[style], 1, 4 * word))
            p.emit(rv.R(rv.OPFP, 0, 0, 1, 1, 2))
        else:
            # flw f3 or f2 in turn; fadd.s f1, f1, <the one that was loaded by the pair before>
            load, add = (3, 2) if n % 2 == 0 else (2, 3)
            p.emit(rv.I(rv.LOADFP, 2, load, 2, 4 * (n % 32)) if style == 'flw' else rv.I(rv.LOADFP, 2, load, 3, 4 * (FLW_WORD[style] + n % 32)))
            p.emit(rv.R(rv.OPFP, 0, 0, 1, 1, add))
    if kind == 'trace':
        p.csr(6, 0, rv.CSR_MSTATUS, 8)
        for k in range(8):
            p.lw(18, 0, 3)                     # the trace mask, from the DRAM
            p.csr(2, 0, rv.CSR_MIE, 18)
            align(offset); pair(); pair()
            p.csr(1, 0, rv.CSR_MIE, 0); p.csr(1, 0, rv.CSR_MIP, 0)
    elif kind == 'live':
        p.label('wait'); p.lw(11, 0, 2); p.br(0, 11, 0, 'wait'); p.jal(0, 'changed')
        p.label('back'); p.jal(0, 'dump')
        align()
        p.label('changed'); p.emit(rv.NOP); p.emit(rv.NOP); p.emit(rv.NOP); p.jal(0, 'back')
    elif kind.startswith('first-bump'):
        # flw f8, 0(x26); addi x26, x26, 4; flw f9, 0(x26); addi x26, x26, 4: each FLW is off the
        # pointer that the ADDI right before it bumped
        base, word = (3, 32) if kind.endswith('dram') else (2, 0)
        p.li(20, 4); p.csr(1, 0, rv.CSR_CREDIT, 20)
        p.addi(26, base, 4 * word)
        align()
        for k in range(32):
            p.emit(rv.I(rv.LOADFP, 2, 8, 26, 0)); p.emit(rv.I(rv.OPI, 0, 26, 26, 4))
            p.emit(rv.I(rv.LOADFP, 2, 9, 26, 0)); p.emit(rv.I(rv.OPI, 0, 26, 26, 4))
    elif kind.startswith('first-fsw'):
        # flw f8; addi; fsw f9; fadd.s f1, f1, f8: the fadd.s waits for the FLW, its FSW does not
        base = 3 if kind.endswith('dram') else 2
        p.li(20, 4); p.csr(1, 0, rv.CSR_CREDIT, 20)      # several loads can be on their way
        align()
        for k in range(64):
            p.emit(rv.I(rv.LOADFP, 2, 8, base, 4 * (k % 16)))           # flw f8
            p.addi(10, 10, 1)
            p.emit(rv.S(rv.STOREFP, 2, 2, 9, 4 * (64 + k % 16)))        # fsw f9: pairs with the fadd.s
            p.emit(rv.R(rv.OPFP, 0, 0, 1, 1, 8))                        # fadd.s f1, f1, f8
    elif kind.startswith('first'):
        base = 3 if kind.endswith('dram') else 2
        p.li(20, 4); p.csr(1, 0, rv.CSR_CREDIT, 20)      # several loads can be on their way
        align()
        for k in range(64):
            if 'flw' not in kind:
                p.emit(rv.I(rv.LOADFP, 2, 8, base, 4 * (k % 16)))        # flw f8
                p.lw(10, 64 + 4 * (k % 16), base)                        # lw x10: pairs with the fadd.s
                p.emit(rv.R(rv.OPFP, 0, 0, 1, 1, 8))                     # fadd.s f1, f1, f8
                p.emit(rv.R(rv.OP, 0, 0, 11, 11, 10))                    # add x11, x11, x10
            elif kind == 'first-flw-mixed':
                # flw f(k+1); fadd.s acc, acc, f(k): eight load registers, four accumulators
                if k == 0: p.emit(rv.I(rv.LOADFP, 2, 8, 2, 0)); align()
                p.emit(rv.I(rv.LOADFP, 2, 8 + (k + 1) % 8, 2 if (k + 1) % 4 < 2 else 3, 4 * ((k + 1) % 16)))
                p.emit(rv.R(rv.OPFP, 0, 0, 4 + k % 4, 4 + k % 4, 8 + k % 8))
            elif k % 2 == 0:
                p.emit(rv.I(rv.LOADFP, 2, 8, base, 4 * (k % 16)))        # flw f8
                p.emit(rv.I(rv.LOADFP, 2, 9, base, 64 + 4 * (k % 16)))   # flw f9: pairs with the fadd.s
                p.emit(rv.R(rv.OPFP, 0, 0, 1, 1, 8))                     # fadd.s f1, f1, f8
                p.emit(rv.R(rv.OPFP, 0, 0, 4, 4, 9))                     # fadd.s f4, f4, f9
    elif kind == 'forced-flwbusy':
        # eight FLWs from the DRAM, then sixteen from DMEM back to back: their responses come
        # back while the FLWs from DMEM keep the first write port busy, and are forced in
        p.li(20, 16); p.csr(1, 0, rv.CSR_CREDIT, 20)
        align()
        for f in range(16, 24):
            p.emit(rv.I(rv.LOADFP, 2, f, 3, 4 * (f - 16)))           # flw f16..f23, from the DRAM
        for k, f in enumerate(list(range(8, 16)) + list(range(24, 32))):
            p.emit(rv.I(rv.LOADFP, 2, f, 2, 4 * k))                  # flw, from DMEM: 2.0, 3.0, ...
        p.emit(0x0000000f)                                           # fence
    elif kind == 'flw-together':
        align()
        for k in range(3): p.emit(rv.I(rv.LOADFP, 2, 8 + k, 2, 4 * k))             # flw f8, f9, f10
        align()                                                       # each pair within a line
        for k in range(64):
            p.emit(rv.I(rv.LOADFP, 2, 8 + (k + 3) % 8, 2, 4 * ((k + 3) % 32)))     # flw f(8 + (k+3)%8)
            p.emit(rv.R(rv.OPFP, 0, 0, 16 + k % 4, 16 + k % 4, 8 + k % 8))         # fadd.s f(16+k%4) += f(8+k%8)
    elif kind == 'fsw-flw':
        # flw f8 or f9; fsw of what it loaded; fadd.s f1, f1, f2: the FSW is in ID while the FLW
        # is in EXE. The FLWs load DMEM words 0..31 above x2 (fsw-flw-dmem) or DRAM words
        # 32..63 (fsw-flw-dram); the FSWs store to DMEM words 64..95 above x2
        dram = offset == 1
        align()
        for k in range(32):
            p.emit(rv.NOP)
            p.emit(rv.I(rv.LOADFP, 2, 8 + k % 2, 3 if dram else 2, 4 * ((32 if dram else 0) + k)))
            p.emit(rv.S(rv.STOREFP, 2, 2, 8 + k % 2, 4 * (64 + k)))
            p.emit(rv.R(rv.OPFP, 0, 0, 1, 1, 2))
    elif kind == 'fsw-together':
        align()
        for k in range(64):
            p.emit(rv.S(rv.STOREFP, 2, 2, 16 + k % 8, 4 * (64 + k % 32)))              # fsw f(16 + k%8)
            p.emit(rv.R(rv.OPFP, 0, 0, 24 + k % 4, 24 + k % 4, 2))                     # fadd.s f(24+k%4) += f2
    elif kind == 'bump-waw-int':
        # lw x10 from the DRAM, then a bump whose ADDI writes x10 from x26: it waits for the load,
        # and the ADDI's value stays; x26 follows x10
        p.li(20, 4); p.csr(1, 0, rv.CSR_CREDIT, 20)
        p.addi(26, 2, 0)
        align()
        for k in range(16):
            p.lw(10, 4 * k, 3)                                  # x10 from the DRAM
            p.emit(rv.I(rv.LOADFP, 2, 8, 26, 0))                # flw f8, 0(x26)
            p.emit(rv.I(rv.OPI, 0, 10, 26, 4))                  # addi x10, x26, 4: waits for the load
            p.emit(rv.I(rv.OPI, 0, 26, 10, 0))                  # addi x26, x10, 0
    elif kind == 'bump-waw-fp':
        # an FDIV or a load from the DRAM on its way to f8 or f9, then a bump whose FLW loads it
        p.li(20, 4); p.csr(1, 0, rv.CSR_CREDIT, 20)
        p.addi(26, 2, 0)
        align()
        for k in range(16):
            f = 8 + k % 2
            if k % 4 < 2: p.emit(rv.R(rv.OPFP, 0, 0x0c, f, 2, 3))              # fdiv.s f8/f9, f2, f3
            else: p.emit(rv.I(rv.LOADFP, 2, f, 3, 4 * k))                       # flw f8/f9 from the DRAM
            p.emit(rv.I(rv.LOADFP, 2, f, 26, 0))                # flw f8/f9, 0(x26): waits for it
            p.emit(rv.I(rv.OPI, 0, 26, 26, 4))                  # addi x26, x26, 4
            p.emit(rv.NOP)
    elif kind == 'fdiv-flags':
        p.li(24, 0x7f7fffff); p.fmv_w_x(3, 24)                       # f3 = the largest float
        p.li(24, 0); p.fmv_w_x(10, 24)                               # f10 = +0.0
        p.csr(5, 0, rv.CSR_FFLAGS, 0)                                # csrrwi x0, fflags, 0
        align()
        p.emit(rv.R(rv.OPFP, 0, 0x08, 5, 3, 3))                      # fmul.s f5, f3, f3: OF and NX
        p.emit(rv.R(rv.OPFP, 0, 0x0c, 4, 1, 10))                     # fdiv.s f4, f1, f10: DZ
        p.csr(5, 0, rv.CSR_FRM, 0)                                   # csrrwi x0, frm, 0
        p.csr(1, 10, rv.CSR_FFLAGS, 0)                               # csrrw x10, fflags, x0: 0x0d
        p.csr(2, 11, rv.CSR_FFLAGS, 0)                               # csrrs x11, fflags, x0: 0
    elif kind == 'fdiv-wait':
        p.li(24, 0x40400000); p.fmv_w_x(3, 24)                       # f3 = 3.0
        align()
        p.emit(rv.I(rv.LOADFP, 2, 8, 3, 0))                          # flw f8, from the DRAM
        p.emit(rv.R(rv.OPFP, 0, 0x0c, 4, 2, 3))                      # fdiv.s f4, f2, f3: 1.0 / 3.0
        for k in range(64):
            p.emit(rv.R(rv.OPFP, 0, 0, 10 + k % 4, 2, 2))            # fadd.s f10..f13, f2, f2
        p.csr(2, 19, rv.CSR_FFLAGS, 0)
    else:
        if kind == 'irq':
            p.li(20, 0x10000); p.csr(1, 0, rv.CSR_MIE, 20); p.csr(6, 0, rv.CSR_MSTATUS, 8)
        if kind == 'stress':
            p.li(24, 0); p.fmv_w_x(3, 24); p.emit(rv.R(rv.OPFP, 0, 0x0c, 4, 2, 3))   # fdiv.s f4, f2, f3
            for f in range(8, 16):
                p.emit(rv.I(rv.LOADFP, 2, f, 3, (f - 8) * 4)); p.lw(f, (f - 8) * 4, 3)
        align(offset)
        for k in range(64):
            if kind == 'stress' and k % 4 == 0: p.sw(10, 64 + (k % 8) * 4, 3)
            pair()
        p.csr(2, 19, rv.CSR_FFLAGS, 0)
    # what was stored, loaded back into f8 and f9 (FSW streams) or f10 and f11 (fsw-flw)
    if style == 'bumpw':
        p.emit(0x0000000f)
        p.emit(rv.I(rv.LOADFP, 2, 8, 2, 4 * 64)); p.emit(rv.I(rv.LOADFP, 2, 9, 2, 4 * 95))
    if style in FSW_WORD:
        p.emit(0x0000000f)
        lo = FSW_WORD[style] - (512 if style == 'fsw' else 0)
        p.emit(rv.I(rv.LOADFP, 2, 8, FSW_BASE[style], 4 * lo)); p.emit(rv.I(rv.LOADFP, 2, 9, FSW_BASE[style], 4 * (lo + 31)))
    if kind == 'fsw-flw':
        p.emit(0x0000000f)
        p.emit(rv.I(rv.LOADFP, 2, 10, 2, 4 * 64)); p.emit(rv.I(rv.LOADFP, 2, 11, 2, 4 * 95))
    # dump the state to the host and finish
    p.label('dump'); p.csr(7, 0, rv.CSR_MSTATUS, 8); p.emit(0x0000000f)
    for x in [10, 11, 19]: p.host_store(x, 0x100 + x, 25)
    for f in [1, 4, 8, 9, 10, 11, 12, 13, 14, 15] + ([] if style == 'int' else [2, 3]) + (list(range(16, 32)) if kind == 'forced-flwbusy' else []):
        p.fmv_x_w(24, f); p.host_store(24, 0x140 + f, 25)
    p.csr(2, 24, rv.CSR_FCSR, 0); p.host_store(24, 0x160, 25)
    p.host_store(29, 0x1f0, 25); p.host_store(31, 0x1f1, 25); p.finish()
    p.label('__halt'); p.jal(0, '__halt')
    return p, start, npairs[0]

def specifications():
    """(kind, style of the stream, tag, timing plusargs, line offset of the stream, host events)"""
    for t in range(72, 200):
        yield 'irq', 'int', 'irq-%d' % t, ['+lat=4'], 0, [(t, 0, 0x3fff, 1)]
    for offset in range(4):
        yield 'trace', 'int', 'trace-%d' % offset, ['+lat=80', '+jitter=30', '+reorder', '+seed=91'], offset, []
    for lat in [0, 1, 3, 15, 60, 120]:
        yield 'stress', 'int', 'stress-%d' % lat, ['+lat=%d' % lat, '+jitter=10', '+burst=8', '+bp_fwd=80', '+reorder', '+seed=713'], 0, []
    yield 'dense', 'int', 'dense-cold', ['+icache_words=0', '+lat=50', '+jitter=30', '+burst=4', '+bp_fwd=60', '+reorder', '+seed=217'], 0, []
    yield 'live', 'int', 'live-line', ['+lat=3'], 0, []
    for t in [85, 90, 95, 100, 105, 110]:
        yield 'dense', 'int', 'freeze-%d' % t, ['+lat=4'], 0, [(t, 0, 0x8000, 1), (t + 40, 0, 0x8000, 0)]
    yield 'first-dram', 'int', 'first-dram', ['+lat=30'], 0, []
    yield 'first-dmem', 'int', 'first-dmem', ['+lat=4'], 0, []
    # the stream of FLW pairs
    for style in ('flw', 'flwr'):
        for t in range(72, 200, 2):
            yield 'irq', style, '%s-irq-%d' % (style, t), ['+lat=4'], 0, [(t, 0, 0x3fff, 1)]
        yield 'dense', style, style + '-cold', ['+icache_words=0', '+lat=50', '+jitter=30', '+burst=4', '+bp_fwd=60', '+reorder', '+seed=217'], 0, []
    for offset in range(4):
        yield 'trace', 'flw', 'flw-trace-%d' % offset, ['+lat=80', '+jitter=30', '+reorder', '+seed=91'], offset, []
    for lat in [0, 15, 120]:
        yield 'stress', 'flwr', 'flwr-stress-%d' % lat, ['+lat=%d' % lat, '+jitter=10', '+burst=8', '+bp_fwd=80', '+reorder', '+seed=713'], 0, []
    for t in [85, 95, 105]:
        yield 'dense', 'flw', 'flw-freeze-%d' % t, ['+lat=4'], 0, [(t, 0, 0x8000, 1), (t + 40, 0, 0x8000, 0)]
    yield 'first-flw-dram', 'int', 'first-flw-dram', ['+lat=30'], 0, []
    yield 'first-flw-dmem', 'int', 'first-flw-dmem', ['+lat=4'], 0, []
    yield 'first-flw-mixed', 'int', 'first-flw-mixed', ['+lat=30'], 0, []
    yield 'fdiv-wait', 'int', 'fdiv-wait', ['+lat=40'], 0, []
    yield 'flw-together', 'int', 'flw-together', ['+lat=4'], 0, []
    yield 'fdiv-flags', 'int', 'fdiv-flags', ['+lat=4'], 0, []
    for lat in range(1, 20):        # (from 20 on no FLW waits in MEM, from 22 on nothing is forced)
        yield 'forced-flwbusy', 'int', 'forced-flwbusy-%d' % lat, ['+lat=%d' % lat], 0, []
    # the stream of FSW pairs (level 3)
    for style in ('fsw', 'fswr'):
        for t in range(72, 200, 8):
            yield 'irq', style, '%s-irq-%d' % (style, t), ['+lat=4'], 0, [(t, 0, 0x3fff, 1)]
        yield 'dense', style, style + '-cold', ['+icache_words=0', '+lat=50', '+jitter=30', '+burst=4', '+bp_fwd=60', '+reorder', '+seed=217'], 0, []
    for offset in range(4):
        yield 'trace', 'fsw', 'fsw-trace-%d' % offset, ['+lat=80', '+jitter=30', '+reorder', '+seed=91'], offset, []
    for lat in [0, 15, 120]:
        yield 'stress', 'fswr', 'fswr-stress-%d' % lat, ['+lat=%d' % lat, '+jitter=10', '+burst=8', '+bp_fwd=80', '+reorder', '+seed=713'], 0, []
    for t in [85, 95, 105]:
        yield 'dense', 'fsw', 'fsw-freeze-%d' % t, ['+lat=4'], 0, [(t, 0, 0x8000, 1), (t + 40, 0, 0x8000, 0)]
    yield 'fsw-flw', 'int', 'fsw-flw-dmem', ['+lat=4'], 0, []
    yield 'fsw-flw', 'int', 'fsw-flw-dram', ['+lat=30'], 1, []
    yield 'first-fsw-dram', 'int', 'first-fsw-dram', ['+lat=30'], 0, []
    yield 'first-fsw-dmem', 'int', 'first-fsw-dmem', ['+lat=4'], 0, []
    yield 'fsw-together', 'int', 'fsw-together', ['+lat=4'], 0, []
    # the stream of pointer bumps (level 4)
    for style in ('bump', 'bumpr', 'bumpw'):
        for t in range(72, 200, 8):
            yield 'irq', style, '%s-irq-%d' % (style, t), ['+lat=4'], 0, [(t, 0, 0x3fff, 1)]
        yield 'dense', style, style + '-cold', ['+icache_words=0', '+lat=50', '+jitter=30', '+burst=4', '+bp_fwd=60', '+reorder', '+seed=217'], 0, []
    for offset in range(4):
        yield 'trace', 'bump', 'bump-trace-%d' % offset, ['+lat=80', '+jitter=30', '+reorder', '+seed=91'], offset, []
    for lat in [0, 15, 120]:
        yield 'stress', 'bumpr', 'bumpr-stress-%d' % lat, ['+lat=%d' % lat, '+jitter=10', '+burst=8', '+bp_fwd=80', '+reorder', '+seed=713'], 0, []
    for t in [85, 95, 105]:
        yield 'dense', 'bump', 'bump-freeze-%d' % t, ['+lat=4'], 0, [(t, 0, 0x8000, 1), (t + 40, 0, 0x8000, 0)]
    yield 'first-bump-dmem', 'int', 'first-bump-dmem', ['+lat=4'], 0, []
    yield 'first-bump-dram', 'int', 'first-bump-dram', ['+lat=30'], 0, []
    yield 'bump-waw-int', 'int', 'bump-waw-int', ['+lat=30'], 0, []
    yield 'bump-waw-fp', 'int', 'bump-waw-fp', ['+lat=30'], 0, []

def flw_pairs(kind, style, npairs):
    """how many FLWs (FSWs) must have been the first of a pair, at least (level 2; 3)"""
    if kind == 'trace': return None             # no pairs while the trace interrupt is enabled
    if kind == 'stress': return npairs // 2     # a store between the pairs moves some across a line
    # not one that is right behind a CSR instruction, nor one whose FP instruction an interrupt took away
    return npairs - 2

def pair_level(kind, style, npairs):
    """the lowest level of dual issue at which the case issues pairs, or None if it need not"""
    if style in BUMP_TABLE or kind.startswith(('bump-', 'first-bump')): return 4                     # pointer bumps
    if style in FSW_WORD or kind.startswith(('first-fsw', 'fsw-')): return 3                         # FSW;FP pairs
    if style in ('flw', 'flwr') or kind.startswith('first-flw') or kind == 'flw-together': return 2   # FLW;FP pairs
    if npairs or kind in ('first-dram', 'first-dmem'): return 1             # integer;FP pairs
    return None

def expected_f1(kind, style, npairs):
    """f1 at the end, as the hex digits of the dump."""
    if kind.startswith('first-bump'): return '3f800000'
    if kind.startswith('first'):
        # 1.0 plus the 1.0 that each fadd.s on f1 adds: 64 of them, or 32 behind FLW pairs;
        # the mixed stream leaves f1 alone (its sums are in f4 to f7, of which f4 is dumped)
        return '3f800000' if kind == 'first-flw-mixed' else '42040000' if 'flw' in kind else '42820000'
    if style == 'int' or style in FSW_WORD or style == 'bumpw':
        # 1.0 plus one for every fadd.s of the stream: 2.0, 17.0, 33.0 or 65.0
        return {'live': '40000000', 'trace': '41880000', 'fdiv-wait': '3f800000', 'fdiv-flags': '3f800000', 'forced-flwbusy': '3f800000',
                'flw-together': '3f800000', 'fsw-together': '3f800000', 'fsw-flw': '42040000',
                'bump-waw-int': '3f800000', 'bump-waw-fp': '3f800000'}.get(kind, '42820000')
    # every FP register starts as 1.0 (f3 as 0.0 in the stress cases, for their fdiv)
    f = {1: 1.0, 2: 1.0, 3: 0.0 if kind == 'stress' else 1.0}
    for n in range(npairs):
        load, add = (3, 2) if n % 2 == 0 else (2, 3)
        f[1] = f32(f[1] + f[add])
        f[load] = flw_value(n)
    return '%08x' % f32_bits(f[1])

def expected_stored(kind, style, npairs, mem):
    """{FP register: hex digits} for the stored values that are loaded back at the end"""
    if kind == 'fsw-flw':
        return {10: '%08x' % f32_bits(flw_value(0)), 11: '%08x' % f32_bits(flw_value(31))}
    if kind == 'bump-waw-int':
        return {8: '%08x' % f32_bits(flw_value(15))}
    if kind.startswith('first-bump'):
        return {8: '%08x' % f32_bits(flw_value(62)), 9: '%08x' % f32_bits(flw_value(63))}
    if kind == 'bump-waw-fp':
        return {8: '%08x' % f32_bits(flw_value(14)), 9: '%08x' % f32_bits(flw_value(15))}
    if style == 'bumpw':
        # pair n stores 1.0 + n into word n of the store area; the pointer does not wrap
        w = {k: mem[k] for k in (0, 31)}
        for n in range(npairs):
            if n in w: w[n] = f32_bits(1.0 + n)
        return {8: '%08x' % w[0], 9: '%08x' % w[31]}
    if style not in FSW_WORD: return {}
    # pair n stores f1 before its fadd.s: 1.0 + n; a word nobody stored to keeps what it had
    w = {k: mem[k] for k in (0, 31)}
    for n in range(npairs):
        if n % 32 in w: w[n % 32] = f32_bits(1.0 + n)
    return {8: '%08x' % w[0], 9: '%08x' % w[31]}

def generate(root):
    cases = []
    values = [f32_bits(flw_value(n)) for n in range(32)]
    for kind, style, tag, timing, offset, events in specifications():
        d = os.path.join(root, tag)
        os.makedirs(d, exist_ok=True)
        p, start, npairs = program(kind, offset, style)
        p.write_hex(d + '/prog.hex')
        # (x2 points to DMEM word 512; the FP loads of the first-...-dmem cases add 1.0 each, as those from the DRAM do)
        dmem = [0] * 512 + [0x3f800000 if kind.startswith('first') and kind.endswith(('dmem', 'mixed')) else 0] * 512
        dram = [0x20000 if kind == 'trace' else 0x3f800000] * 128
        if style == 'flw': dmem[FLW_WORD['flw']:FLW_WORD['flw'] + 32] = values
        if style == 'flwr': dram[FLW_WORD['flwr']:FLW_WORD['flwr'] + 32] = values
        if kind == 'forced-flwbusy': dmem[512:528] = [f32_bits(k + 2.0) for k in range(16)]
        if kind == 'flw-together': dmem[512:544] = values
        if kind == 'fsw-flw': dmem[512:544] = values; dram[32:64] = values
        if style in ('bump', 'bumpr') or kind.startswith(('bump-', 'first-bump')): dmem[512:576] = values + values; dram[32:96] = values + values
        if style in FSW_WORD: area = (dmem if style == 'fsw' else dram)[FSW_WORD[style]:]
        elif style == 'bumpw': area = dmem[576:]
        else: area = None
        stored = expected_stored(kind, style, npairs, area)
        rv.write_words(d + '/dmem.hex', dmem)
        rv.write_words(d + '/dram.hex', dram)
        if kind == 'live':
            at = p.labels['changed']
            words = [rv.I(rv.OPI, 0, 10, 10, 1), rv.R(rv.OPFP, 0, 0, 1, 1, 2), rv.NOP, rv.J(0, 4 * (p.labels['back'] - at - 3))]
            # the host replaces all four words in order, then tells the program through DMEM
            events = [(120 + i * 4, 0, (1 << 22) + at + i, w) for i, w in enumerate(words)]
            events.append((150, 0, 512, 1))
        args = ['+prog=%s/prog.hex' % d, '+dmem=%s/dmem.hex' % d, '+dram=%s/dram.hex' % d,
                '+dram_base=81000800', '+pc_init=%d' % start] + timing
        if events:
            with open(d + '/events.txt', 'w') as f:
                f.write(''.join('%d %d %x %x\n' % e for e in events))
            args.append('+events=%s/events.txt' % d)
        cases.append((tag, kind, style, None if style == 'int' else flw_pairs(kind, style, npairs), d, args, expected_f1(kind, style, npairs),
                      pair_level(kind, style, npairs), stored))
    return cases

def one(job):
    (tag, kind, style, paired, d, args, f1, plevel, stored), sims = job
    res = []
    outs = {s: run_sim(p, args, max_cycles=60000) for s, p in sims}
    dg = {s: digest(outs[s]) for s, _ in sims}
    for s, _ in sims:
        x = dg[s]; out = outs[s] or ''
        if x['bad'] or x['finish'] is None: res.append((s, 'bad: %s' % [b[:100] for b in x['bad'][:3]]))
        want = '[HOST] epa=0000141 data=' + f1
        if x['host'].count(want) != 1: res.append((s, 'f1 at the end is not ' + f1))
        for f, v in stored.items():
            if x['host'].count('[HOST] epa=%07x data=%s' % (0x140 + f, v)) != 1:
                res.append((s, 'f%d at the end is not %s (a stored value, loaded back)' % (f, v)))
        if kind == 'irq':
            irq = re.findall(r'^\[IRQ\] c=\d+ mepc<=(\w+)$', out, re.M)
            ret = re.findall(r'^\[MRET\] c=\d+ to (\w+)$', out, re.M)
            if len(irq) != 1 or irq != ret or x['irq'].get('00001f1') != '00000001':
                res.append((s, 'not one interrupt with a matching mret: mepc %s, mret to %s' % (irq, ret)))
        if x['host'] != dg['new']['host']: res.append((s, 'final state: ' + first_diff(dg['new']['host'], x['host'])))
        # a pair must not be slower than its two instructions one after the other
        if kind.startswith('first') and x['finish'] is not None and dg['new']['finish'] is not None and x['finish'] > dg['new']['finish']:
            res.append((s, 'takes %d cycles, more than the %d of this tree with dual issue off' % (x['finish'], dg['new']['finish'])))
        # and where nothing waits, a pointer bump saves the cycle of its ADDI: 64 of them from DMEM
        if kind == 'first-bump-dmem' and x['level'] >= 4 and not dg['new']['level'] and x['finish'] is not None \
                and dg['new']['finish'] is not None and x['finish'] > dg['new']['finish'] - 48:
            res.append((s, 'takes %d cycles: 64 pointer bumps should save 48 or more of the %d with dual issue off' % (x['finish'], dg['new']['finish'])))
        # counter 36 of dual_cov.sv: an FDIV result and an FPU result in one cycle. With one write
        # port (level 1) the FDIV waits for a cycle without one; at level 2 it does not
        if kind == 'fdiv-wait' and x['dualcov']:
            c = x['dualcov'][36]
            if x['level'] == 1 and c < 16:
                res.append((s, 'the result of the FDIV waited for the FPU in %d cycles only' % c))
            if x['level'] >= 2 and not 1 <= c < 16:
                res.append((s, 'the result of the FDIV met a result of the FPU in %d cycles, not in 1 to 15' % c))
            # counter 37: written beside it
            if x['level'] >= 2 and x['dualcov'][37] < 1:
                res.append((s, 'the result of the FDIV was not written beside a result of the FPU'))
        # forced FP responses, and stall_remote_flw_wb (counter 16 of the testbench): an FLW in MEM
        # held while a forced response goes into FLW_WB
        if kind == 'forced-flwbusy':
            m = re.search(r'^\[COV\]((?: \d+)+)', out, re.M)
            held = int(m.group(1).split()[16]) if m else 0
            forced = len(re.findall(r'^\[FORCE\] c=\d+ float', out, re.M))
            if forced < 1 or held < 1:
                res.append((s, 'forced FP responses %d, cycles with an FLW held for one %d: the case tests nothing' % (forced, held)))
        # counter 27 of dual_cov.sv: FLW pairs that left ID together (the FLW from DMEM)
        if kind == 'flw-together' and x['level'] >= 2 and x['dualcov'] and x['dualcov'][27] < 60:
            res.append((s, 'only %d FLW pairs left ID together, not 60 or more' % x['dualcov'][27]))
        if kind == 'fdiv-flags':
            for x_reg, want in ((10, '0000000d'), (11, '00000000')):
                if x['host'].count('[HOST] epa=%07x data=%s' % (0x100 + x_reg, want)) != 1:
                    res.append((s, 'x%d at the end is not %s' % (x_reg, want)))
            # counter 38: the FDIV and the FPU result were written in one cycle, with flags that differ
            if x['level'] >= 2 and x['dualcov'] and x['dualcov'][38] < 1:
                res.append((s, 'the results of the FDIV and the FMUL were not written in one cycle'))
        # counter 26 of dual_cov.sv: FLW pairs; 39: FSW pairs
        if paired is not None and style in ('flw', 'flwr') and x['level'] >= 2 and x['dualcov'] and x['dualcov'][26] < paired:
            res.append((s, 'only %d FLWs were the first of a pair, not %d or more' % (x['dualcov'][26], paired)))
        if paired is not None and style in FSW_WORD and x['level'] >= 3 and x['dualcov'] and x['dualcov'][39] < paired:
            res.append((s, 'only %d FSWs were the first of a pair, not %d or more' % (x['dualcov'][39], paired)))
        if x['level'] >= 3 and x['dualcov']:
            c = x['dualcov']
            # 42: an FSW in front waits for a DMEM FLW in EXE; 43: on the FP scoreboard
            if tag == 'fsw-flw-dmem' and c[42] < 30:
                res.append((s, 'an FSW pair waited for an FLW in EXE in %d cycles only' % c[42]))
            if tag == 'fsw-flw-dram' and c[43] < 30:
                res.append((s, 'an FSW pair waited on the FP scoreboard in %d cycles only' % c[43]))
            # 40: an FSW left ID before its FP instruction; 44: FSW pairs that left ID together
            if kind.startswith('first-fsw') and c[40] < 60:
                res.append((s, 'only %d FSWs left ID before their FP instruction, not 60 or more' % c[40]))
            if kind == 'fsw-together' and c[44] < 60:
                res.append((s, 'only %d FSW pairs left ID together, not 60 or more' % c[44]))
        if x['level'] >= 4 and x['dualcov']:
            c = x['dualcov']
            # 47: pointer bumps issued; 52 and 53: a bump that waits for its ADDI's register, or its FLW's
            if paired is not None and style in BUMP_TABLE and c[47] < paired:
                res.append((s, 'only %d pointer bumps were issued, not %d or more' % (c[47], paired)))
            if kind.startswith('first-bump') and c[47] < 60:
                res.append((s, 'only %d pointer bumps were issued, not 60 or more' % c[47]))
            if kind == 'bump-waw-int' and c[52] < 8:
                res.append((s, 'a pointer bump waited on the integer scoreboard in %d cycles only' % c[52]))
            if kind == 'bump-waw-fp' and c[53] < 8:
                res.append((s, 'a pointer bump waited for the register of its FLW in %d cycles only' % c[53]))
        if kind == 'bump-waw-int' and x['host'].count('[HOST] epa=000010a data=%08x' % (rv.DMEM_BASE + 64)) != 1:
            res.append((s, 'x10 at the end is not %08x' % (rv.DMEM_BASE + 64)))
    if 'ref' in dg:
        a, b = printed(outs['new']), printed(outs['ref'])
        if a != b: res.append(('ref', 'does not print what this tree prints: ' + first_diff(a, b)))
    if res:
        for s, _ in sims:
            with open('%s/%s.log' % (d, s), 'w') as f: f.write(outs[s] or '')
    pairs = {s: (dg[s]['dualcov'] or [0])[0] for s, _ in sims if s.startswith('on')}
    # the simulators that should have issued pairs in this case, at their level
    should = {s for s, _ in sims if s.startswith('on') and plevel is not None and dg[s]['level'] >= plevel}
    return tag, res, {s: dg[s]['finish'] for s, _ in sims}, pairs, should

if __name__ == '__main__':
    ap = argparse.ArgumentParser(usage=__doc__)
    ap.add_argument('--sim', default=os.path.join(BUILD, 'new', 'sim'))
    ap.add_argument('--ref')
    ap.add_argument('--on', action='append', default=[])
    ap.add_argument('--case', action='append')
    ap.add_argument('--jobs', type=int, default=int(os.environ.get('JOBS', 8)))
    a = ap.parse_args()
    sims = [('new', os.path.abspath(a.sim))]
    if a.ref: sims.append(('ref', os.path.abspath(a.ref)))
    sims += [('on%d' % (i + 1), os.path.abspath(p)) for i, p in enumerate(a.on)]
    cases = generate(os.path.join(BUILD, 'cases'))
    if a.case:
        unknown = set(a.case) - {c[0] for c in cases}
        if unknown: sys.exit('unknown cases: ' + ' '.join(sorted(unknown)))
        cases = [c for c in cases if c[0] in a.case]
    nfail = 0; cyc = {}; pairs = {s: 0 for s, _ in sims if s.startswith('on')}; should = set()
    with Pool(a.jobs) as pool:
        for tag, res, fin, np, sh in pool.imap(one, [(c, sims) for c in cases]):
            for s in pairs: pairs[s] += np[s]
            should |= sh
            for s, c in fin.items(): cyc[s] = cyc.get(s, 0) + (c or 0)
            if res:
                nfail += 1
                print('%s: %d findings (logs in %s/cases/%s)' % (tag, len(res), BUILD, tag))
                for s, what in res[:6]: print('   %-4s %s' % (s, what[:230]))
    print('%d cases: %d with findings' % (len(cases), nfail))
    print('cycles: ' + '  '.join('%s %d' % (s, cyc.get(s, 0)) for s, _ in sims))
    if pairs:
        print('pairs issued: ' + '  '.join('%s %d' % (s, n) for s, n in pairs.items()))
        # a simulator with dual issue on that issued no pair where it should have compared nothing
        idle = [s for s in pairs if s in should and pairs[s] == 0]
        if idle:
            print('no pairs issued by %s in cases that pair at its level' % ', '.join(idle))
            sys.exit(1)
    sys.exit(1 if nfail else 0)
