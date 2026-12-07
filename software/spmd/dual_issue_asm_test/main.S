// Dual issue: an integer instruction and the FP instruction after it are issued in the same
// cycle, when both are in one line of the icache (v/vanilla_bean/dual_issue_pair.sv). At
// level 2 the first one can also be an FLW (cases 10 to 16), at level 3 an FSW (cases 17 to 22).
// At level 4 an FLW or FSW also goes with the ADDI that bumps its base register (cases 23 to 29).
// This test puts such pairs where the two halves could get in each other's way, and checks
// what they compute. It must pass with dual issue off and at every level.

#include "bsg_manycore_arch.h"
#include "bsg_manycore_asm.h"

.section .dram, "aw"
dram_data:
  .float 5.0, 6.0, 7.0, 8.0
  .word 0, 0                   // at 16

.data
dmem_data:
  .word 100, 0
  .float 4.0
  .float 9.0, 10.0, 11.0, 12.0 // at 12
  .word 0, 0                   // at 28
  .word 0, 0, 0, 0, 0, 0, 0, 0, 0 // at 36 to 68
  .word 0, 0, 0, 0             // at 72 to 84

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

// 10: an FLW and the FP instruction after it, at each place in a line. The two write the FP
//     regfile in the same cycle.
  li x31, 10
  .balign 16
  flw f5, 12(x10)
  fadd.s f6, f1, f2
  nop
  nop

  nop
  flw f7, 16(x10)
  fsub.s f8, f3, f1
  nop

  nop
  nop
  flw f9, 20(x10)
  fmul.s f10, f2, f3

  expect_f f5, 0x41100000  // 9.0
  expect_f f6, 0x40400000  // 3.0
  expect_f f7, 0x41200000  // 10.0
  expect_f f8, 0x40000000  // 2.0
  expect_f f9, 0x41300000  // 11.0
  expect_f f10, 0x40c00000 // 6.0

// 11: the FP instruction reads what the FLW in front of it loads, in each operand, or writes
//     it. These are not issued together: the FP instruction sees the loaded value, and its
//     own write is the one that stays.
  li x31, 11
  fmv.s f5, f1
  fmv.s f6, f1
  fmv.s f7, f1
  fmv.s f8, f1
  .balign 16
  flw f5, 12(x10)
  fadd.s f11, f5, f1
  flw f6, 16(x10)
  fadd.s f12, f1, f6

  flw f7, 20(x10)
  fmadd.s f13, f1, f2, f7
  flw f8, 24(x10)
  fadd.s f8, f1, f2

  expect_f f11, 0x41200000 // 9 + 1 = 10.0
  expect_f f12, 0x41300000 // 1 + 10 = 11.0
  expect_f f13, 0x41500000 // 1 * 2 + 11 = 13.0
  expect_f f8, 0x40400000  // 3.0, not the 12.0 that was loaded

// 12: FLW pairs back to back. Each FP instruction adds what the FLW of the pair before loaded.
  li x31, 12
  fmv.s f5, f1
  .balign 16
  flw f6, 12(x10)
  fadd.s f5, f5, f1
  flw f7, 16(x10)
  fadd.s f5, f5, f6

  flw f6, 20(x10)
  fadd.s f5, f5, f7
  flw f7, 24(x10)
  fadd.s f5, f5, f6

  fadd.s f5, f5, f7
  expect_f f5, 0x42300000  // 1 + 1 + 9 + 10 + 11 + 12 = 44.0

// 13: right behind an FLW pair, an FP instruction reads both results, and FSWs store both.
  li x31, 13
  .balign 16
  flw f5, 12(x10)
  fadd.s f6, f2, f3
  fadd.s f7, f5, f6
  nop

  flw f8, 16(x10)
  fmul.s f9, f2, f3
  fsw f8, 28(x10)
  fsw f9, 32(x10)

  lw x5, 28(x10)
  lw x6, 32(x10)
  expect_f f7, 0x41600000  // 9 + 5 = 14.0
  expect_x x5, 0x41200000  // 10.0
  expect_x x6, 0x40c00000  // 6.0

// 14: FLW pairs with the FLW from the DRAM, and a local one among them.
  li x31, 14
  .balign 16
  flw f5, 0(x11)
  fadd.s f9, f1, f2
  flw f6, 4(x11)
  fadd.s f10, f2, f2

  flw f7, 12(x10)
  fadd.s f11, f3, f3
  flw f8, 8(x11)
  fmadd.s f12, f9, f10, f11

  fadd.s f13, f5, f6
  fadd.s f14, f7, f8
  expect_f f12, 0x41900000 // 3 * 4 + 6 = 18.0
  expect_f f13, 0x41300000 // 5 + 6 = 11.0
  expect_f f14, 0x41800000 // 9 + 7 = 16.0

// 15: an FDIV, then a load from the DRAM, are on their way to a register when an FLW pair
//     loads that register again. The FLW waits for them, and its value is the one that stays.
  li x31, 15
  .balign 16
  fdiv.s f5, f3, f2
  flw f5, 12(x10)
  fadd.s f6, f1, f1
  nop

  flw f7, 0(x11)
  flw f7, 16(x10)
  fadd.s f8, f2, f2
  nop

  expect_f f5, 0x41100000  // 9.0, not 1.5
  expect_f f7, 0x41200000  // 10.0, not 5.0
  expect_f f6, 0x40000000  // 2.0
  expect_f f8, 0x40800000  // 4.0

// 16: a taken branch in front of an FLW pair, then a jump to its FP half.
  li x31, 16
  fmv.s f5, f1
  fmv.s f6, f1
  .balign 16
  beq x0, x0, 4f
  flw f5, 12(x10)
  fadd.s f6, f6, f1
  nop

4:
  expect_f f5, 0x3f800000  // 1.0: nothing was loaded
  expect_f f6, 0x3f800000  // 1.0
  .balign 16
  j 5f
  flw f5, 12(x10)
5:
  fadd.s f6, f6, f1
  nop

  expect_f f5, 0x3f800000  // 1.0: nothing was loaded
  expect_f f6, 0x40000000  // 2.0

// 17: an FSW and the FP instruction after it, at each place in a line. The FSW reads what it
//     stores through the read port that the FP instruction does not use.
  li x31, 17
  .balign 16
  fsw f2, 36(x10)
  fadd.s f5, f1, f2
  nop
  nop

  nop
  fsw f3, 40(x10)
  fmul.s f6, f2, f3
  nop

  nop
  nop
  fsw f1, 44(x10)
  fsub.s f7, f3, f1

  lw x5, 36(x10)
  lw x6, 40(x10)
  lw x7, 44(x10)
  expect_x x5, 0x40000000  // 2.0
  expect_x x6, 0x40400000  // 3.0
  expect_x x7, 0x3f800000  // 1.0
  expect_f f5, 0x40400000  // 3.0
  expect_f f6, 0x40c00000  // 6.0
  expect_f f7, 0x40000000  // 2.0

// 18: the FP instruction of an FSW pair writes what the FSW stores: the FSW stores the value
//     from before. The second FSW stores to the DRAM.
  li x31, 18
  fmv.s f5, f3
  fmv.s f6, f2
  .balign 16
  fsw f5, 48(x10)
  fadd.s f5, f5, f1
  fsw f6, 16(x11)
  fmul.s f6, f6, f3

  lw x5, 48(x10)
  lw x6, 16(x11)
  expect_x x5, 0x40400000  // 3.0, not 4.0
  expect_x x6, 0x40000000  // 2.0, not 6.0
  expect_f f5, 0x40800000  // 4.0
  expect_f f6, 0x40c00000  // 6.0

// 19: the FSW of a pair stores what was just written: by the FPU, by an FLW from DMEM (still in
//     EXE when the pair is in ID), by an FLW from the DRAM, by an FDIV. The FSW waits for each,
//     and its FP instruction with it.
  li x31, 19
  .balign 16
  fadd.s f5, f2, f3
  fsw f5, 52(x10)
  fadd.s f9, f1, f1
  nop

  nop
  flw f6, 12(x10)
  fsw f6, 56(x10)
  fadd.s f10, f2, f2

  flw f7, 4(x11)
  fsw f7, 60(x10)
  fadd.s f11, f3, f3
  nop

  fdiv.s f8, f3, f2
  fsw f8, 64(x10)
  fadd.s f12, f1, f2
  nop

  lw x5, 52(x10)
  lw x6, 56(x10)
  lw x7, 60(x10)
  lw x8, 64(x10)
  expect_x x5, 0x40a00000  // 5.0
  expect_x x6, 0x41100000  // 9.0
  expect_x x7, 0x40c00000  // 6.0
  expect_x x8, 0x3fc00000  // 1.5
  expect_f f9, 0x40000000  // 2.0
  expect_f f10, 0x40800000 // 4.0
  expect_f f11, 0x40c00000 // 6.0
  expect_f f12, 0x40400000 // 3.0

// 20: an FSW followed by an FMA is not issued with it: the FMA reads its third operand through
//     the port that the FSW would use.
  li x31, 20
  .balign 16
  fsw f3, 36(x10)
  fmadd.s f5, f1, f2, f3
  nop
  nop

  lw x5, 36(x10)
  expect_x x5, 0x40400000  // 3.0
  expect_f f5, 0x40a00000  // 1 * 2 + 3 = 5.0

// 21: the FP instruction of an FSW pair waits for an FLW from the DRAM, and the FSW goes first.
  li x31, 21
  .balign 16
  flw f5, 8(x11)
  fsw f2, 40(x10)
  fadd.s f6, f5, f1
  nop

  lw x5, 40(x10)
  expect_x x5, 0x40000000  // 2.0
  expect_f f6, 0x41000000  // 7 + 1 = 8.0

// 22: a taken branch in front of an FSW pair, then a jump to its FP half.
  li x31, 22
  sw x0, 44(x10)
  fmv.s f5, f1
  .balign 16
  beq x0, x0, 6f
  fsw f2, 44(x10)
  fadd.s f5, f5, f1
  nop

6:
  lw x5, 44(x10)
  expect_x x5, 0           // nothing was stored
  expect_f f5, 0x3f800000  // 1.0
  .balign 16
  j 7f
  fsw f2, 44(x10)
7:
  fadd.s f5, f5, f1
  nop

  lw x5, 44(x10)
  expect_x x5, 0           // nothing was stored
  expect_f f5, 0x40000000  // 2.0

// 23: a pointer bump, an FLW and the ADDI on its base register behind it, at each place in a
//     line. Each ADDI's result is the base of the next FLW.
  li x31, 23
  addi x12, x10, 12
  .balign 16
  flw f5, 0(x12)
  addi x12, x12, 4
  nop
  nop

  nop
  flw f6, 0(x12)
  addi x12, x12, 4
  nop

  nop
  nop
  flw f7, 0(x12)
  addi x12, x12, 4

  sub x5, x12, x10
  expect_x x5, 24
  expect_f f5, 0x41100000  // 9.0
  expect_f f6, 0x41200000  // 10.0
  expect_f f7, 0x41300000  // 11.0

// 24: FSW pointer bumps back to back: each FSW stores through the pointer that the ADDI before
//     it bumped.
  li x31, 24
  addi x12, x10, 72
  .balign 16
  fsw f1, 0(x12)
  addi x12, x12, 4
  fsw f2, 0(x12)
  addi x12, x12, 4

  fsw f3, 0(x12)
  addi x12, x12, 4
  nop
  nop

  lw x5, 72(x10)
  lw x6, 76(x10)
  lw x7, 80(x10)
  expect_x x5, 0x3f800000  // 1.0
  expect_x x6, 0x40000000  // 2.0
  expect_x x7, 0x40400000  // 3.0

// 25: the ADDI of a bump writes another register, or x0, and the next instruction reads it.
  li x31, 25
  addi x12, x10, 12
  .balign 16
  flw f5, 0(x12)
  addi x13, x12, 100
  add x14, x13, x13
  nop

  flw f6, 4(x12)
  addi x0, x12, 100
  add x15, x0, x13
  nop

  sub x5, x13, x10
  sub x6, x14, x13
  sub x6, x6, x10
  sub x7, x15, x13
  expect_x x5, 112
  expect_x x6, 112
  expect_x x7, 0
  expect_f f5, 0x41100000  // 9.0
  expect_f f6, 0x41200000  // 10.0

// 26: bumps with the FLW from the DRAM and the FSW to the DRAM: the ADDI's result still goes
//     to the register file, and is read right after.
  li x31, 26
  mv x12, x11
  .balign 16
  flw f5, 0(x12)
  addi x12, x12, 4
  flw f6, 0(x12)
  addi x12, x12, 12

  fsw f5, 0(x12)
  addi x12, x12, 4
  sub x13, x12, x11
  nop

  lw x5, 16(x11)
  expect_x x13, 20
  expect_x x5, 0x40a00000  // 5.0
  expect_f f5, 0x40a00000  // 5.0
  expect_f f6, 0x40c00000  // 6.0

// 27: the ADDI of a bump writes a register that a load from the DRAM is on its way to, and the
//     FLW of another loads a register that an FDIV is on its way to: each bump waits, and its
//     own value stays.
  li x31, 27
  addi x12, x10, 12
  .balign 16
  lw x13, 0(x11)
  flw f5, 0(x12)
  addi x13, x12, 4
  nop

  fdiv.s f6, f3, f2
  flw f6, 4(x12)
  addi x12, x12, 8
  nop

  sub x5, x13, x10
  sub x6, x12, x10
  expect_x x5, 16
  expect_x x6, 20
  expect_f f5, 0x41100000  // 9.0
  expect_f f6, 0x41200000  // 10.0, not 1.5

// 28: a taken branch in front of a bump, then a jump to its ADDI.
  li x31, 28
  addi x12, x10, 12
  fmv.s f5, f1
  .balign 16
  beq x0, x0, 8f
  flw f5, 0(x12)
  addi x12, x12, 4
  nop

8:
  sub x5, x12, x10
  expect_x x5, 12          // nothing was bumped
  expect_f f5, 0x3f800000  // 1.0: nothing was loaded
  .balign 16
  j 9f
  flw f5, 0(x12)
9:
  addi x12, x12, 4
  nop

  sub x5, x12, x10
  expect_x x5, 16          // the ADDI only
  expect_f f5, 0x3f800000  // 1.0: nothing was loaded

// 29: an FLW and an ADDI on another register, and an ADDI in front of an FLW: not bumps.
  li x31, 29
  addi x12, x10, 12
  addi x13, x10, 16
  .balign 16
  flw f5, 0(x12)
  addi x13, x13, 4
  addi x12, x12, 4
  flw f6, 0(x12)

  sub x5, x13, x10
  expect_x x5, 20
  expect_f f5, 0x41100000  // 9.0
  expect_f f6, 0x41200000  // 10.0

pass:
  bsg_asm_finish(IO_X_INDEX, 0)
pass_loop:
  beq x0, x0, pass_loop
fail:
  bsg_asm_fail_reg(IO_X_INDEX, x31)
fail_loop:
  beq x0, x0, fail_loop
