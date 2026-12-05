// Dual issue: an integer instruction and the FP instruction after it are issued in the same
// cycle, when both are in one line of the icache (v/vanilla_bean/dual_issue_pair.sv).
// This test puts such pairs where the two halves could get in each other's way, and checks
// what they compute. It must pass with dual issue on and off.

#include "bsg_manycore_arch.h"
#include "bsg_manycore_asm.h"

.section .dram, "aw"
dram_data:
  .float 5.0, 6.0, 7.0, 8.0

.data
dmem_data:
  .word 100, 0
  .float 4.0

// x31 is the number of the case, which the fail packet carries.
.macro expect_x reg, val
  li x30, \val
  bne \reg, x30, fail
.endm

.macro expect_f freg, bits
  fmv.x.s x29, \freg
  li x30, \bits
  bne x29, x30, fail
.endm

.text
.option norvc
  bsg_asm_init_regfile

  // f1 = 1.0, f2 = 2.0, f3 = 3.0
  li x1, 0x3f800000
  li x2, 0x40000000
  li x3, 0x40400000
  fmv.s.x f1, x1
  fmv.s.x f2, x2
  fmv.s.x f3, x3
  la x10, dmem_data
  la x11, dram_data

// 1: a pair at each place in a line. The last one is split between two lines, so its halves
//    are issued one after the other.
  li x31, 1
  .balign 16
  addi x5, x0, 1
  fadd.s f5, f1, f2
  nop
  nop

  nop
  addi x6, x0, 2
  fsub.s f6, f3, f1
  nop

  nop
  nop
  addi x7, x0, 3
  fmul.s f7, f2, f3

  nop
  nop
  nop
  addi x8, x0, 4

  fadd.s f8, f3, f3
  expect_x x5, 1
  expect_x x6, 2
  expect_x x7, 3
  expect_x x8, 4
  expect_f f5, 0x40400000 // 3.0
  expect_f f6, 0x40000000 // 2.0
  expect_f f7, 0x40c00000 // 6.0
  expect_f f8, 0x40c00000 // 6.0

// 2: pairs back to back. Each FP half needs the result of the one before, so every pair waits.
  li x31, 2
  .balign 16
  addi x5, x0, 10
  fadd.s f5, f1, f1
  addi x5, x5, 10
  fadd.s f5, f5, f1

  addi x5, x5, 10
  fadd.s f5, f5, f1
  addi x5, x5, 10
  fmadd.s f5, f5, f2, f5

  expect_x x5, 40
  expect_f f5, 0x41400000 // ((1+1)+1+1)*2 + 4 = 12.0

// 3: the integer half waits for a load, and the FP half with it.
  li x31, 3
  .balign 16
  lw x5, 0(x10)
  addi x6, x5, 1
  fmul.s f6, f2, f2
  nop

  expect_x x6, 101
  expect_f f6, 0x40800000 // 4.0

// 4: the FP half waits for a local FLW, then for an FLW from the DRAM.
  li x31, 4
  .balign 16
  flw f5, 8(x10)
  addi x6, x0, 7
  fmul.s f6, f5, f5
  nop

  flw f7, 0(x11)
  addi x7, x0, 8
  fadd.s f8, f7, f1
  nop

  expect_x x6, 7
  expect_x x7, 8
  expect_f f6, 0x41800000 // 16.0
  expect_f f8, 0x40c00000 // 6.0

// 5: a store and a load as the integer half.
  li x31, 5
  .balign 16
  sw x7, 4(x10)
  fadd.s f5, f1, f2
  lw x5, 4(x10)
  fsub.s f6, f2, f1

  expect_x x5, 8
  expect_f f5, 0x40400000 // 3.0
  expect_f f6, 0x3f800000 // 1.0

// 6: x0 as the destination of the integer half.
  li x31, 6
  .balign 16
  addi x0, x7, 5
  fadd.s f5, f2, f2
  add x5, x0, x0
  fmul.s f6, f3, f3

  expect_x x5, 0
  expect_f f5, 0x40800000 // 4.0
  expect_f f6, 0x41100000 // 9.0

// 7: a taken branch in front of a pair. It is predicted not taken, so the pair is on its way
//    when the branch resolves. Neither half may take effect.
  li x31, 7
  li x5, 1
  fmv.s f5, f1
  .balign 16
  beq x0, x0, 1f
  addi x5, x5, 1
  fadd.s f5, f5, f1
  nop

1:
  expect_x x5, 1
  expect_f f5, 0x3f800000 // 1.0

// 8: a jump to the FP half of a pair. The integer half is not executed.
  li x31, 8
  .balign 16
  j 2f
  addi x5, x5, 1
2:
  fadd.s f5, f5, f1
  nop

  expect_x x5, 1
  expect_f f5, 0x40000000 // 2.0

// 9: FP halves write the FP regfile while four FLWs from the DRAM return and write it too.
  li x31, 9
  li x5, 0
  li x6, 16
  fmv.s f5, f1
  .balign 16
  flw f10, 0(x11)
  flw f11, 4(x11)
  flw f12, 8(x11)
  flw f13, 12(x11)

3:
  addi x5, x5, 1
  fadd.s f5, f5, f1
  addi x6, x6, -1
  fsgnj.s f6, f5, f5

  bne x6, x0, 3b
  fadd.s f14, f10, f11
  fadd.s f15, f12, f13
  expect_x x5, 16
  expect_f f5, 0x41880000  // 17.0
  expect_f f6, 0x41880000
  expect_f f14, 0x41300000 // 11.0
  expect_f f15, 0x41700000 // 15.0

pass:
  bsg_asm_finish(IO_X_INDEX, 0)
pass_loop:
  beq x0, x0, pass_loop
fail:
  bsg_asm_fail_reg(IO_X_INDEX, x31)
fail_loop:
  beq x0, x0, fail_loop
