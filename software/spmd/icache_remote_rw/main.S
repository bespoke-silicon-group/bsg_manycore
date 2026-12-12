// icache_remote_rw: tile (0,0) writes and reads the icache of tile (1,0).
//
// A tile reaches another tile's icache through the window at word EPA 0x2000:
//   0x2000 + slot                   the word in that icache slot; a store writes it as the
//                                   word at PC = slot, where the loader put that PC
//   0x2000 + ICACHE_ENTRIES + slot  the PC (byte address) of the word in that slot; loads only
//
// 1. Tile 1 calls patch_fn, which returns 1, and keeps the result in its DMEM.
// 2. Tile 0 reads it, and freezes tile 1, as the loader does before it writes an icache.
// 3. Tile 0 reads the words of patch_fn's block from tile 1's icache, and their PCs: the
//    words must be the program's, as in DRAM, and the PCs patch_fn's.
// 4. Tile 0 writes a new block over patch_fn, word by word in order, and reads it back.
// 5. Tile 0 unfreezes tile 1. A freeze is a reset of the core, so tile 1 starts the program
//    again, and its DMEM, which keeps its contents, tells it that this is the second run.
//    It calls patch_fn again: the new code returns 2 through a taken branch, whose target
//    the icache computed when the word was written. DRAM still holds the old code, so 2 can
//    only come from the icache.
//
// The icache writes a block once it has all its words, and a refill between the stores of
// a block would mix the two blocks. A frozen tile does not fetch, and this program fits in
// the icache, so that tile 1 has no refill outstanding either: the loader put every PC p in
// slot p and nothing ever misses. That also keeps patch_fn's block in the way the stores
// replace, with more than one way. Before the freeze tile 1 waits for its requests to
// finish (fence), because the freeze resets the core's count of them.

#include "bsg_manycore_arch.h"
#include "bsg_manycore_asm.h"

#if ICACHE_BLOCK < 4
#error "the new block of patch_fn needs 4 words (the Makefile sets ICACHE_BLOCK)"
#endif

#define WINDOW_WORD (4 * 0x2000)                       // byte EPA of slot 0's word
#define WINDOW_PC   (4 * (0x2000 + ICACHE_ENTRIES))    // byte EPA of slot 0's PC
#define DRAM_TEXT   0x80000000                         // where the loader puts the program
#define TILE1       bsg_asm_remote_ptr(1, 0, 0)
#define TILE1_FREEZE bsg_asm_remote_ptr(1, 0, CSR_BASE_ADDR + CSR_FREEZE)

.option norvc
.option norelax

.data
me:     .word -1   // 0 on tile (0,0), 1 on tile (1,0)
// tile 1's
second: .word 0    // tile 0 has patched patch_fn: this is the second run
before: .word 0    // what patch_fn returned in the first run
after:  .word 0    // and in the second
// the new block of patch_fn: return 2 through a taken branch
new_block:
  addi a0, x0, 2
  beq x0, x0, 1f
  addi a0, x0, 99
1:
  jalr x0, 0(ra)
  .rept ICACHE_BLOCK - 4
  nop
  .endr

.text
_start:
  j start
  .rept ICACHE_BLOCK - 1
  nop
  .endr

// the second icache block, which tile 0 replaces in tile 1's icache
patch_fn:
  addi a0, x0, 1
  jalr x0, 0(ra)
  .rept ICACHE_BLOCK - 2
  nop
  .endr

start:
  bsg_asm_init_regfile

  // Which tile am I? Each tile stores 0 to tile (0,0)'s "me", then waits for its own. Tile
  // (0,0) sees 0 and gives tile (1,0) a 1. (Tile 1 does this again after its unfreeze: its
  // "me" is already 1, and tile 0's stays 0.)
  la s0, me
  li t0, bsg_asm_remote_ptr(0, 0, 0)
  add t0, t0, s0
  sw x0, 0(t0)
wait_me:
  lw t0, 0(s0)
  bltz t0, wait_me
  bnez t0, tile1
  li t0, TILE1
  add t0, t0, s0
  li t1, 1
  sw t1, 0(t0)

tile0:
  // 1-2. tile 1 runs the old patch_fn; then freeze it, and wait until it is frozen
  la t0, before
  li t1, TILE1
  add t0, t0, t1
wait_before:
  lw a2, 0(t0)
  beqz a2, wait_before
  li a1, 1
  li a3, 1
  bne a2, a3, fail
  li t0, TILE1_FREEZE
  li t1, 1
  sw t1, 0(t0)
  fence

  la s4, patch_fn                       // its PC, which is its slot in bytes
  li s0, bsg_asm_remote_ptr(1, 0, WINDOW_WORD)
  add s0, s0, s4                        // tile 1's window: the words of patch_fn's block
  li s1, bsg_asm_remote_ptr(1, 0, WINDOW_PC)
  add s1, s1, s4                        // and their PCs
  li s2, DRAM_TEXT
  add s2, s2, s4                        // patch_fn in DRAM
  la s3, new_block

  // 3. the old block: the program's words, at patch_fn's PCs
  li a1, 3
  .set i, 0
  .rept ICACHE_BLOCK
  lw a2, 4*i(s0)
  lw a3, 4*i(s2)
  bne a2, a3, fail
  lw a2, 4*i(s1)
  addi a3, s4, 4*i
  bne a2, a3, fail
  .set i, i+1
  .endr

  // 4. write the new block, in order, and read it back
  .set i, 0
  .rept ICACHE_BLOCK
  lw t0, 4*i(s3)
  sw t0, 4*i(s0)
  .set i, i+1
  .endr
  li a1, 4
  .set i, 0
  .rept ICACHE_BLOCK
  lw a2, 4*i(s0)
  lw a3, 4*i(s3)
  bne a2, a3, fail
  lw a2, 4*i(s1)
  addi a3, s4, 4*i
  bne a2, a3, fail
  .set i, i+1
  .endr

  // 5. tell tile 1 that its next run is the second, unfreeze it, and wait for its result
  la t0, second
  li t1, TILE1
  add t0, t0, t1
  li t1, 1
  sw t1, 0(t0)
  li t0, TILE1_FREEZE
  sw x0, 0(t0)
  la t0, after
  li t1, TILE1
  add t0, t0, t1
wait_after:
  lw a2, 0(t0)
  beqz a2, wait_after
  li a1, 5
  li a3, 2
  bne a2, a3, fail

pass:
  bsg_asm_finish(IO_X_INDEX, 0)
pass_loop:
  j pass_loop

// a1: the step, a2: what was read, a3: what was expected
fail:
  bsg_asm_print_reg(IO_X_INDEX, a1)
  bsg_asm_print_reg(IO_X_INDEX, a2)
  bsg_asm_print_reg(IO_X_INDEX, a3)
  bsg_asm_fail(IO_X_INDEX, 0)
fail_loop:
  j fail_loop

tile1:
  // run patch_fn, wait for every request to finish, and keep the result of this run
  call patch_fn
  fence
  la t0, before
  lw t1, second
  beqz t1, 1f
  la t0, after
1:
  sw a0, 0(t0)
tile1_loop:
  j tile1_loop
