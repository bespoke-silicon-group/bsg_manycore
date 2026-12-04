// icache_ring_test: RING loops, each 4096 bytes apart in program space, run
// in a ring (loop k jumps to loop k+1, the last one back to loop 0). Every
// loop's blocks map to the same icache sets for any geometry up to 4 KB per
// way, so a set sees RING different blocks. With RING = ways + 1 (the default,
// from BSG_MACHINE_ICACHE_WAYS) the ring does not fit, so visits keep missing
// and the replacement logic picks victims with every way full. The loops add
// up dram_arr; a wrong victim or a corrupted way changes the sum or the
// control flow.

#include "bsg_manycore_arch.h"
#include "bsg_manycore_asm.h"

#if RING < 1
#error "RING must be at least 1 (the Makefile sets it)"
#endif

#define N 360
#define ANSWER (N*(N-1)/2)

.section .dram, "aw"
dram_arr:
  .set i, 0
  .rept N
  .word i
  .set i, i+1
  .endr

.text
  bsg_asm_init_regfile

test_init:
  li s0, N
  la s1, dram_arr
  li s2, 0 // sum
  j loop0

// loop k sits at 4096*(k+1) and jumps to loop (k+1) mod RING
.org 4096
loop0:
  .set k, 0
  .rept RING
  .org 4096*(k+1)
  lw t0, 0(s1)
  add s2, s2, t0
  addi s1, s1, 4
  addi s0, s0, -1
  beq x0, s0, check_result
  j loop0 + 4096*((k+1) % RING)
  .set k, k+1
  .endr

.org 4096*(RING+1)
check_result:
  li t0, ANSWER
  bne t0, s2, fail

pass:
  bsg_asm_finish(IO_X_INDEX, 0)
pass_loop:
  j pass_loop
fail:
  bsg_asm_print_reg(IO_X_INDEX, s2)
  bsg_asm_fail(IO_X_INDEX, 0)
fail_loop:
  j fail_loop
