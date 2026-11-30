// The trace interrupt is taken after every instruction. With dual issue
// (v/vanilla_bean/dual_issue_pair.sv) this must also hold for an integer instruction, or an
// FLW, and the FP instruction after it, which are otherwise issued together, including the
// two that come right after the instruction that enables the trace interrupt.

#include "bsg_manycore_arch.h"
#include "bsg_manycore_asm.h"

.data
flw_data:
  .float 6.0, 7.0

.section .text
.option norvc
.option norelax
.globl _start

_remote_interrupt:
  j fail
_trace_interrupt:
  j trace_handler

// s0: trace mask; s6: number of trace interrupts; s9: the return address the next one must have.
_start:
  bsg_asm_init_regfile
  csrw mstatus, zero
  csrw mie, zero
  csrw mip, zero
  li s0, 0x20000
  li t0, 0x3f800000 // 1.0
  fmv.s.x f1, t0
  fmv.s.x f2, t0
  la s9, traced
  addi s9, s9, 4
  csrsi mstatus, 8

  // The instruction that enables the trace interrupt ends a line and two pairs fill the
  // next one, so the first pair is fetched while that instruction is in ID.
  .balign 16
  nop
  nop
  nop
  csrs mie, s0
traced:
  addi t1, t1, 1
  fadd.s f1, f1, f2
  addi t1, t1, 1
  fadd.s f1, f1, f2
  // This one is traced too, but its interrupt is not taken, as it disables it.
  csrc mie, s0
  csrw mip, zero

  // one interrupt after each of the four instructions (the handler checks where each returns)
  li t4, 4
  bne s6, t4, fail
  // and each of them executed once
  li t4, 2
  bne t1, t4, fail
  fmv.x.s t5, f1
  li t4, 0x40400000 // 3.0
  bne t5, t4, fail

  // The same with an FLW in front of each FP instruction.
  la s7, flw_data
  la s9, traced_flw
  addi s9, s9, 4
  .balign 16
  nop
  nop
  nop
  csrs mie, s0
traced_flw:
  flw f3, 0(s7)
  fadd.s f1, f1, f2
  flw f4, 4(s7)
  fadd.s f1, f1, f2
  csrc mie, s0
  csrw mip, zero

  li t4, 8
  bne s6, t4, fail
  fmv.x.s t5, f1
  li t4, 0x40a00000 // 5.0
  bne t5, t4, fail
  fmv.x.s t5, f3
  li t4, 0x40c00000 // 6.0
  bne t5, t4, fail
  fmv.x.s t5, f4
  li t4, 0x40e00000 // 7.0
  bne t5, t4, fail

  bsg_asm_finish_reg(IO_X_INDEX, s6)
pass_loop:
  j pass_loop

trace_handler:
  csrr t0, mepc
  bne t0, s9, fail
  addi s9, s9, 4
  addi s6, s6, 1
  csrc mip, s0
  mret

fail:
  csrw mstatus, zero
  bsg_asm_fail_reg(IO_X_INDEX, s6)
fail_loop:
  j fail_loop
