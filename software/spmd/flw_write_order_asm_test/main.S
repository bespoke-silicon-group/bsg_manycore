// An FP register that is written twice keeps the second value, also when the
// second value is a load response that is back before the first is written.
//
//   fadd.s f5, f2, f2     (or an FLW from DMEM)   nobody reads this result
//   flw    f5, 0(x19)     from the DRAM
//
// The first result can reach the write port together with a forced response.
// Each trial makes a burst of them: 16 FLWs read a block that is not in its
// vcache, so their responses come back together, one per cycle, while FP
// results keep the write port busy. The time from those FLWs to the two
// instructions is swept a cycle at a time by jumping into a row of nops, so
// that in one trial the first result is at the write port when the first
// response is forced.
//
// The burst and the second value have to come from different vcaches, and the
// second value from a near one, so that it is back before the burst is over.
// The addresses here do that on pod_1x1_4X2Y and on pod_1x1. A machine that
// spreads addresses over its vcaches in another way may not get there, and
// the test then passes without having tested this.

#include "bsg_manycore_arch.h"
#include "bsg_manycore_asm.h"

#define TRIALS 64

.section .dram, "aw"
.balign 1024
  .space 32               // the second block of a kilobyte
dram_word:
  .float 3.0

.data
dmem_word:
  .float 5.0

// \older: the instruction that writes f5 first
.macro sweep older:vararg
  li x20, 0               // nops that this trial runs
1:
  .irp r, 8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23
  flw f\r, 4 * (\r % 8)(x18)
  .endr
  la x6, 2f
  slli x7, x20, 2
  sub x6, x6, x7
  jr x6
  .rept TRIALS
  nop
  .endr
2:
  fadd.s f1, f2, f2
  fadd.s f3, f2, f2
  fadd.s f4, f2, f2
  fadd.s f1, f2, f2
  \older
  flw f5, 0(x19)
  .rept 4
  fadd.s f6, f2, f2
  fadd.s f7, f2, f2
  .endr
  fence
  fmv.x.s x28, f5
  bne x28, x29, fail
  addi x18, x18, 1024     // a block that has not been read yet, in the same vcache
  addi x20, x20, 1
  blt x20, x21, 1b
.endm

.text
  bsg_asm_init_regfile

  li x1, 0x3f800000
  fmv.s.x f2, x1          // 1.0
  la x8, dmem_word
  la x19, dram_word
  flw f5, 0(x19)          // from here on this block is in its vcache
  fence
  li x18, 0x81000060      // the blocks of the bursts, far above the program
  li x21, TRIALS
  li x29, 0x40400000      // 3.0

// the older result comes from the FPU
_test1:
  li x31, 1
  sweep fadd.s f5, f2, f2

// the older result is an FLW from DMEM
_test2:
  li x31, 2
  sweep flw f5, 0(x8)

pass:
  bsg_asm_finish(IO_X_INDEX, 0)
pass_loop:
  beq x0, x0, pass_loop
// the fail packet carries the number of the failing test
fail:
  bsg_asm_fail_reg(IO_X_INDEX, x31)
fail_loop:
  beq x0, x0, fail_loop
