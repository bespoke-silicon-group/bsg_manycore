# Dual-issue vanilla core: handoff

This file carries over a design conversation so that work can continue inside the `bsg_manycore` repository. Read it fully before proposing or writing anything. It is meant to live at `docs/dual_issue/HANDOFF.md`, with the model in `docs/dual_issue/model/`. Unprefixed line numbers such as `:1625` refer to `v/vanilla_bean/vanilla_core.sv` at commit `fe04697c` (28 Nov 2026), before any dual-issue change; re-check them if the tree has moved.

Sections 1 and 3 to 7 are the original design. Sections 2 and 8 to 12 were updated on 29 Nov 2026, after the base int;FP pairing was written and tested, and again after two independent reviews (11.2, 11.3); 5.9 says where the RTL differs from the design. 5.10 and 11.4 came after that, with a change to how the two instructions of a pair leave ID.

## 1. Goal

Make the vanilla core (`v/vanilla_bean/`) a dual-issue in-order processor, starting with the simplest variant: one integer-lane instruction and one FP instruction issue in the same cycle. The owner's four goals, in his words: minimize source code changes, get the expected performance benefit, minimize area and cycle-time penalty, keep the code readable and easy to understand.

## 2. Status

Done
- The code reading in section 4 was checked against the RTL at `fe04697c`: line references and latencies are right.
- **Base int;FP pairing is in RTL** (5.2, 5.3, 5.9), off by default. It is turned on by building with `+define+BSG_VANILLA_DUAL_ISSUE=1`. Changed: `vanilla_core.sv`, `icache.sv`, `bsg_vanilla_pkg.sv`, `bsg_vanilla_defines.svh` (+202 -44 lines) and the new `dual_issue_pair.sv` (62 lines).
- **The first instruction of a pair does not wait for the second** (5.7, 5.10): it leaves ID by itself when only the FP instruction has to wait. One flop, and 66 lines added and 17 removed in `vanilla_core.sv`. Tested as in 11.4; not reviewed yet.
- It is tested in simulation, on and off, and was reviewed independently (section 11). With it off, every regression and random run was cycle for cycle what it was before; the synthesized netlists have not been compared.
- The model was checked against the RTL: same cycles per iteration on every loop tried (6.1).
- Plan steps 1 and 2 were measured as far as this repository allows (8.1, 8.2).
- Simulation-only modules count both the EXE and the FP_EXE instruction of a cycle: profiler, stall classifier, PC histogram, tracer.
- Tests added: `software/spmd/dual_issue_asm_test`, `software/spmd/interrupt_tests/trace_dual_issue_test.S`, the single-tile testbench with its random and directed programs (`testbenches/single_tile`) and the icache unit test (`testbenches/icache`).

Not done
- **Nothing has been synthesized.** Costs are still counts from reading the code. The gate "no cycle-time loss" is open.
- FLW;FP, bump and FSW;FP (5.4 to 5.6).
- The GCC tune (section 7). Measurements use loops reordered by the model's scheduler.
- A machine configuration parameter for the feature (section 9).

## 3. Ground rules the owner set

- Rescheduling by the compiler is assumed. An in-order superscalar gets nothing from code scheduled for single issue, so "as compiled today" numbers are not interesting. Unrolling, several accumulators for reductions, and `restrict`/noalias pointers are likewise assumed.
- Prefer restrictions that the compiler can always satisfy if they remove hardware (see the same-pointer rule in 5.5).

## 4. What the code says

Fetch and decode
- The icache SRAM holds a tag plus a line of `icache_block_size_in_words_p` instructions (4 in `testbenches/common/v/spmd_testbench.sv:29`). One word is muxed out by the low PC bits (`icache.sv:241`). The neighbour word is therefore available at 3 of 4 PC alignments. A pair must sit in one line.
- Each stored word is `icache_instr_s`: instruction bits [31:2] plus `lower_cout` and `lower_sign` in place of bits [1:0] (`bsg_vanilla_pkg.sv:49`). Those two bits are the precomputed branch/JAL target carry and sign; `lower_sign` is also the branch prediction (`icache.sv:311`). They are meaningless for words that are not a branch or JAL.
- Fill: words arrive one per cycle and are buffered; the whole line is written when its last word arrives (`icache.sv:155-193`). Loader writes and miss refills use the same path (`vanilla_core.sv:1255-1267`). Lines are never partially updated.
- Decode (`cl_decode`, `vanilla_core.sv:224`) and both regfile read addresses (`:270`, `:331`) are driven by the IF-stage instruction. Regfiles are synchronous-read; data appears in ID. Next-PC logic is at `:1178-1217`.

Two lanes already exist after ID
- Integer lane: `exe_r` -> MEM -> WB. FP lane: `fp_exe_ctrl_r`/`fp_exe_data_r` -> FPU1 -> FPU2 -> FP regfile write. Today exactly one is live per cycle; an FP op alone sends a ghost through EXE so `npc_r` stays right (`:1625`).
- `decode_s.is_fp_op` means "goes to FP_EXE". FLW and FSW are **integer-lane** instructions that touch the FP regfile.

Shared resources that constrain pairing
- Integer `MUL` uses the FMA multiplier and `fpu1_rd_r` inside `fpu_float` (`fpu_float_fma.sv:72`, `fpu_float.sv:161-164`).
- FP compares, FCLASS, FCVT.W[U].S and FMV.X.W (`is_fpu_int_op`) write an integer register through MEM/WB (`:1746`).
- FCVT.S.W[U] and FMV.W.X read integer rs1 through `frs1_select_mux` (`:532`) with no forwarding (`stall_bypass_fp_rs1`, `:1397`).
- FSW reads its FP source on FP regfile read port 1 and un-recodes it in ID (`:578`, `:617`); nothing forwards into it (`stall_bypass_int_frs2`, `:1405`).
- A local FLW writes the FP regfile from FLW_WB (`:1076`), 3 cycles after ID. An `fpu_float` op also writes 3 cycles after ID. The FP regfile has one write port; the priority mux is the FP_WB block (`:1907`).
- FDIV/FSQRT and remote FLW share the float scoreboard's single score port (`:1709`).
- CSR instructions can read or write `frm`/`fflags` (`stall_fcsr`, `:1492`).
- One remote request per cycle: `lsu` drives a single `remote_req_o`, and `remote_req_counter_r` counts one issue per cycle (`:1439-1456`). DMEM is a 1RW memory (`:958`), shared with remote accesses.
- The trace interrupt sets `mip.trace` once per issued instruction (`:1583`, `mcsr.sv:192`).

Latencies (producer in ID at cycle t; earliest cycle a dependent can issue), from the stall and forwarding logic
- integer ALU -> integer: t+1. Local integer load or MUL -> integer: t+2.
- any integer result -> FP op taking integer rs1: t+4 (waits for the regfile).
- `fpu_float` op or local FLW -> FP op: t+3 (forwarded from the FP regfile write data).
- `fpu_float` op or local FLW -> FSW: t+4 (waits for the regfile).

Other facts
- `regfile.sv` instantiates `regfile_synth` (flops) unless `harden_p` is set; `regfile_hard` uses `bsg_mem_3r1w_sync`. basejump_stl has `bsg_mem_multiport` (asynchronous read, several write ports) and `bsg_mem_2rw_sync_mask_write_byte`, but no synchronous-read memory with two write ports.
- `scoreboard.sv` has one destination port; `num_clear_port_p` already exists.
- The LSU has its own address adder (`lsu.sv:62`), separate from the ALU. The ALU is idle during a load or store.
- `vanilla_core_profiler.sv` counts one event per cycle in a single else-if chain with FP ops first (`:531`); the total already adds both lanes (`:523`). `vanilla_core_trace.sv` and the PC histogram assume one PC per cycle.

## 5. Design

### 5.1 Pairings (older instruction ; younger instruction)

All pairs require: both words in the same icache line, trace interrupt enable (`mie.trace`) off, and the feature parameter on. The pair issues as a unit: one `stall_id` for both.

| Name | Older | Younger | Extra condition |
|---|---|---|---|
| int;FP (base) | integer-lane instruction, not: FP op, FLW, FSW, MUL, CSR, branch, JAL, JALR, MRET | `is_fpu_float_op` that reads no integer register (FADD, FSUB, FMUL, FMADD family, FSGNJ*, FMIN, FMAX) | none: integer and FP registers are disjoint, so no dependency is possible |
| FLW;FP | FLW | as above | FLW's rd differs from the FP op's rs1, rs2, rs3 and rd |
| bump | FLW or FSW | ADDI | the ADDI's rs1 is the load/store's base register (same pointer). No dependency check needed |
| FSW;FP | FSW | two-operand `fpu_float` op (not FMA) | none |

Why control transfers are excluded as the older instruction: the younger FP op would be on the fall-through path and would have to be squashed in FP_EXE from branch resolution, a new path through the most timing-critical logic in EXE.

Rejected or deferred
- FP;int order: after rescheduling it only buys the closing branch riding with an FP op (2.5%), and it puts a 32-bit mux on the integer instruction inside the next-PC loop.
- ALU op with the closing branch: 0.2%, needs a third integer regfile read port.
- Two FLWs per cycle: the largest remaining gain on local data (10-12%) but needs a second DMEM read port, a second load data path (about 100 flops, a second recoder), split logic for remote pairs, and gives nothing for DRAM data.

### 5.2 Base int;FP

IF
- `icache.sv`: output the next word of the line and the pair flag (5.3). The read-skip logic (`:232`) must use the carry of `pc_low + 1 + pair` instead of "PC at last word".
- A second `cl_decode` on the next word; only its FP outputs are used, synthesis removes the rest.
- Next PC: the final fall-through leg becomes pc+1 or pc+2 words.
- FP regfile read addresses come from the FP instruction (next word when paired).

ID
- `id_signals_s` gains `dual` and an **FP-lane view**: the FP instruction, `is_fp_op`, `read_frs1/2/3`, `write_frd`, `fp_decode`, and "FP op takes integer rs1". For an unpaired instruction both views describe the same instruction, so behaviour is unchanged. `id_r.decode` stays purely the integer instruction's decode, so nothing FP-related leaks into `exe_n.decode`.
- Rule for readers of the code: **integer-lane logic reads `id_r.instruction`/`id_r.decode`; FP-lane logic reads the FP view.**
- FP-lane logic to switch over: float scoreboard ports (`:353`), FP forwarding control (`:1508`), `stall_bypass_fp_frs` (`:1386`), the FP terms of `stall_depend_local_load` (`:1374`), `stall_fdiv_busy` (`:1482`), `fp_exe_ctrl_n` and the rounding mode (`:1663`).
- Places that mix lanes and need care: `select_rs1_to_fp_exe` (`:1507`), `stall_bypass_fp_rs1` (`:1397`), the `is_fp_op` selects in `stall_depend_long_op` (`:1364`) and `stall_bypass` (`:1413`), and the EXE ghost (`:1625`).
- FP-side register compares can no longer share the integer ones: about eight more 5-bit comparators.

EXE
- `exe_signals_s` gains `dual`; `npc_n` (`:789`) adds one word for a pair. Nothing else changes: regfiles, FPU, forwarding muxes are untouched.

Estimated cost: a second word mux on the icache line, the FP half of a decoder, a pc+2 incrementer, a 15-bit mux on the FP regfile read addresses, about 30 ID flops, about eight 5-bit comparators.

### 5.3 Pair detect at icache fill

Do this from the start; it fixes the fetch interface for every pairing and takes pair detect out of the next-PC loop.

- At fill, compare each incoming word with the previous word of the line and compute "this word and the next issue together". All static checks live here: instruction classes, FLW-versus-FP-source compares, the same-pointer compare.
- Storage with no SRAM growth: put the flag in the older word's `lower_sign` slot. The older word of every pairing is never a branch or JAL, so the slot is free. (Alternative: three extra bits per line.)
- At read:
  - the **raw** bit selects pc+1/pc+2 in the fall-through leg and feeds the read-skip logic. No mask is needed: a backward branch or JAL takes the redirect leg first, and a forward branch stores 0 in that slot.
  - the raw bit may also drive the FP regfile read-address mux (a branch word then presents don't-care addresses).
  - a **masked** bit (`& ~is_branch & ~is_jal`, and `& ~mie.trace`) is what gets latched into ID as `dual` and gates the FP-view flags and read enables.
- An icache miss must force no pair.

### 5.4 FLW;FP

- Second write port on the FP regfile: loads (FLW_WB, remote FLW response) on one port, FPU results (`fpu_float`, FDIV/FSQRT) on the other. This also means a forced remote FLW response no longer has to stall for an FPU result.
- FP operand forwarding muxes (`:548-570`) go from 2:1 to 3:1 with three more compares.
- Float scoreboard needs a second destination check (the FLW's rd and the FP op's rd).
- Four 5-bit compares in pair detect (at fill).
- Decide first whether the target flow uses the flop regfile or the hardened one; the hardened one needs a new macro.
- From the review of the base step (11.2). What stands in the way is the single write port, the single destination check and the single clear port of the scoreboard, not the pair rule. Within a pair, the FP op must not read the FLW's destination (compare each source it really reads) nor write it. A remote FLW response and an FDIV result can then clear two scoreboard entries in one cycle. The local-load and the FPU write-back need their own valid and write handling through forced responses and stalls. Look again at FSW, which has no forwarding. The assertion that the first half writes no FP register has to change.

### 5.5 Bump: ADDI on the same pointer rides with FLW/FSW

Example: `flw f15,12(x10)` ; `addi x10,x10,16`.

- Because both read the same register, the LSU computes pointer+offset and the idle ALU computes pointer+immediate from the same EXE operand (`exe_r.rs1_val`). No extra adder, no operand mux, no regfile read-address mux, no forwarding change: the bump result is the ordinary ALU result.
- ID carries the ADDI's immediate and destination and a flag. At ID->EXE the entry's `instruction` is an ADDI word (so the ALU runs unmodified) while `decode` and `mem_addr_op2` are the load/store's.
- EXE and MEM each hold one `rd` shared by integer and FP destinations; the pair has one of each, so each stage needs a second field.
- Control spots that key on assumptions the pair breaks:
  1. a remote load puts a bubble into MEM (`:1740`); the ADDI result must still go through;
  2. MEM takes load data as the integer result whenever `local_load` is set (`:1818`, `:1859`); it must not for an FLW;
  3. `int_remote_load_in_exe` (`:1344`) and the integer terms of `stall_depend_local_load` (`:1372`) treat "load and writes rd" as an integer load.
- Integer scoreboard destination is the ADDI's rd.
- Cost: about 30 flops and one 5-bit compare at fill. Gains nothing until FLW;FP is in (without it the ADDIs already pair with FP ops).

### 5.6 FSW;FP

- The FSW borrows the FP regfile read port that a two-operand FP op leaves idle: a 5-bit mux on the third read address and a 33-bit mux ahead of the FSW un-recoder (`:578`). Keep the strict FSW stall rule (`stall_bypass_int_frs2`). FMA partners would need a fourth read port; not worth it.

### 5.7 Hazard to watch

A pair issues as a unit. An FLW paired with an FP op that is waiting on an earlier result is held back too, and its load-to-use delay starts later. Add a profiler counter for "pair stalled with one half ready" and decide from data whether to let a pair split in ID (older half issues alone, FP op stays). Splitting was not designed.

For the base int;FP pairing, splitting is worth nothing on the corpus (`perf/split_study.py`, the model's rules with this one change, group's GCC 9.2): 5% of the pairs (retuned flags) to 17% (unrolling only) wait for their FP half with the integer half ready, but the loops take the same number of cycles when such pairs may split, 649 and 676. The FP chain sets the pace, not the integer half. Look again with FLW;FP, where the half that is held back is a load.

**It does not take FLW;FP.** In the base pairing the first instruction can be a load too, and an FP instruction that waits for an FP load then holds it back. `flw f8; lw x10; fadd.s f1,f1,f8; add x11,x11,x10`, 64 times on one tile: 409 cycles with dual issue off, 472 with the pair issued as a unit. With the data in the DRAM (response latency 30) it is 2520 against 4696, because the two loads follow one another instead of being on their way together. So a pair could be slower than no pair. On the loops of 6.1 and in the repository's regression this never shows: there the first instruction of a pair is a pointer bump or a counter, and nothing waits for those. The split was built after all (5.10). It is small, and with it the first instruction of a pair leaves ID exactly when it would have left alone.

### 5.8 Verification approach proposed

- Feature behind a parameter, off by default; with it off the design must be unchanged.
- With it on: per-register write sequences and the store sequence must match the single-issue run across the regression (cycle counts differ, architectural state must not).
- Directed tests: a pair at each line offset; flush, interrupt, icache miss and forced remote-FLW writeback landing on a pair; a stall on either half; trace interrupt on; x0 as a destination.
- Testbench: split the profiler's chain into one per lane; tracer and PC histogram need two PCs per cycle.

### 5.9 As built (base int;FP)

Where the RTL differs from 5.2 and 5.3, and why.

- **One flag, not a raw and a masked one.** 5.3 lets the raw bit pick pc+1 or pc+2 and masks only what goes to ID. That skips the FP instruction while the trace interrupt is enabled: ID takes one instruction, the PC moves by two. The icache now outputs one signal, `dual_o`, masked for branch, JAL and the enable from the core; the next PC, the read-skip logic and ID all use it.
- **No pair right behind a CSR instruction.** `mie.trace` changes on the clock edge on which the instruction behind the CSR instruction enters ID, so that instruction is not paired (`dual_en` in `vanilla_core.sv`). Without this, the two instructions after `csrs mie` are issued together and the trace interrupt comes one instruction late.
- **The mark is made as the line is written**, not as each word arrives: all words are there, and one generate loop over the line holds it (three `dual_issue_pair` instances for a 4-word line). A word that needs its `lower_sign` (branch, JAL) keeps it; every other word gets the mark or 0.
- **`dual_issue_pair.sv` holds the pairing rule** in one place. The integer half is given by opcode: LUI, AUIPC, OP-IMM, LOAD, STORE, and OP without the M extension. So divides, atomics, LR, fences, barrier and cache operations are left out (section 9).
- **FP side of ID**: `id_signals_s` has `dual` and `fp` (`id_fp_signals_s`: instruction and decode). FP-side logic reads the wire `id_fp`, which is `id_r.fp`, or `id_r.instruction`/`id_r.decode` when the parameter is off. The duplicate FP view is then unused and can be optimized away; synthesized flop or netlist equivalence has not been checked.
- **Two decoders, then a mux** (not a mux, then a decoder): the second `cl_decode` works on the next word in parallel with the first, and `dual` selects afterwards. The path into ID grows by one mux.
- Assertions in `vanilla_core.sv` check, for every pair in ID, what the pipeline relies on: neither half needs the other's side, and the trace interrupt is off.

### 5.10 As built: the first instruction of a pair does not wait

Where the RTL differs from 5.1, which has one `stall_id` for both instructions of a pair.

- **Two stalls.** `stall_id_int` is everything that holds the instruction on the integer side of ID, `stall_id_fp` everything that holds the one on the FP side: the terms that were there, sorted. The three that have a part on each side (`stall_depend_long_op`, `stall_depend_local_load`, `stall_bypass`) are written in two parts. Without dual issue, and for an instruction that is alone in ID, both sides are that instruction and both hold it, as before.
- **The first instruction leaves by itself** when it can go and only the FP instruction has to wait (`id_first_only`). It goes to EXE as an instruction that came alone. One flop, `id_first_done_r`, marks the entry in ID from then on, and masks the stalls of the integer side. Fetch waits, as in any stall.
- **The FP instruction leaves later** like an FP instruction that came alone: FP_EXE takes it, and EXE gets the entry that keeps track of the next PC, with the PC of the second word. So EXE, MEM, WB, the FPU and the interrupt logic see two single instructions, and nothing behind ID changes. An interrupt between the two returns to the FP instruction.
- The two leave together whenever both can, and the FP instruction never leaves before the first one.
- ID is not two slots that shift. After the first instruction has left, nothing new enters ID until the FP instruction leaves. With the pairings of 5.1 that loses nothing, as an FP instruction is never the first of a pair. And the PC still moves by one or two words as the mark says, so the stall logic stays out of the next-PC logic.
- Cost: one flop, a mask and an OR more in `stall_id`, and a `+1` on the PC that goes to EXE with the FP instruction. Not synthesized. If the mask turns out to be on the critical path, it can go into the ID register instead (clear the first instruction's decode when it leaves).
- In cycles: the programs of 5.7 take what they take with dual issue off, 409 and 2520. The loops of 6.1 take exactly what they took: 452 cases (15 loops in four orders from four corpora, with local data and with their data in the DRAM), none different. The regression: 11.4.

## 6. Performance model and results

Model (`model/`): parses disassembly, takes innermost loop bodies, and computes steady-state cycles per iteration using the latencies in section 4. For each machine it generates candidate instruction orders with a greedy list scheduler and evaluates each with the hardware rule (pair = adjacent in the binary, same 4-word line, loop head line-aligned, issues as a unit), keeping the best. Baseline is the best order for single issue.

Caveats: static loop bodies, not weighted by trip count; local data unless stated; a simple greedy scheduler; stock GCC 13.2 rather than the group's fork.

Model estimates (not RTL measurements; those are in 6.1) on the retuned corpus: 19 `restrict`-qualified kernel loops, `-O2 -ffast-math -funroll-loops`, three accumulators (662 instructions: 39% FP ops, 32% FLW, 14% ALU, 7% FSW).

| Machine | Cycles | Over single issue |
|---|---|---|
| single issue | 703 | |
| int;FP | 653 | 7.7% |
| int;FP + FLW | 613 | 14.7% |
| int;FP + FLW + bump | 592 | 18.8% |
| int;FP + FLW + bump + FSW | 584 | 20.4% |
| any 2-wide, one memory op per cycle (reference) | 535 | 31.4% |

Further relaxations, gain over int;FP + FLW: two FLWs 12.3% (10.1% if same base register); FP;int order 2.5%; ALU;branch 0.2%. Latency changes, same basis: FP result-to-use 3->2 cycles 8.5%; FLW-to-use 3->2 5.0%; forwarding into FSW 0.7%.

**DRAM data.** With remote loads at 32 cycles (the figure in the group's GCC pipeline description) the same corpus gains about nothing from any dual issue, and FLW pairing came out 3% slower (partly the scheduler, partly the hazard in 5.7). Kernels wait on loads, not on issue slots, unless the code keeps about 32 loads in flight.

Accumulators (unroll 8; cycles per iteration; single / int;FP / +FLW): dot product with one accumulator 27/27/27, with two or more 27/25-26/20-22; sum with one 26/26/26, with three or more 18/17/13-15. Three accumulators always suffice (FPU takes one op per cycle, 3-cycle latency).

The repo's own listing `software/spmd/bsg_attr_noalias_remote_ex/snippets/saxpy_c.md` (unroll 4, noalias, 20 instructions): 20 cycles single issue, 17-18 int;FP, 16-17 with FLW.

Short non-unrolled loops gain about 1%. Loops that cannot hoist loads above stores gain nothing from any pairing.

### 6.1 Model checked against the RTL

`perf/loops.py` (section 12) takes the innermost loops of a listing, makes each one a program for the single-tile testbench (`testbenches/single_tile`) (pointers into DMEM, exit after K iterations) and measures cycles per iteration on the RTL, dual issue off and on. Three orders per loop: as compiled, the model's best order for single issue, the model's best order for int;FP. The orders keep the compiler's registers, so they are plain permutations of the loop body.

- **Model and RTL give the same cycles per iteration in every case**: 4 corpora x 15 loops x 3 orders x 2 machines, 360 comparisons, no difference. (15 of the 19 loops can be run this way; the others have a divide, a branch or an address that depends on loaded data, or more than five pointers.)
- Measured on the RTL, sum over the 15 loops, each machine on its best order. These are cycle counts on loops with local data; what they are worth in time is not known before synthesis gives the clock period:

| Corpus | Single issue | int;FP | Speedup |
|---|---|---|---|
| stock GCC 13.2, retuned flags (the corpus above) | 499 | 469 | 1.064 |
| group's GCC 9.2, flags as in the repo today (no unrolling) | 160 | 160 | 1.000 |
| group's GCC 9.2, `-funroll-loops` | 514 | 486 | 1.058 |
| group's GCC 9.2, `-funroll-loops` and variable expansion | 497 | 458 | 1.085 |

- The model on all 19 loops built with the group's GCC 9.2 and the retuned flags (`perf/model_corpus.py`), registers kept / registers renamed and pointer bumps movable (the mode of the table above):

| Machine | Over single issue |
|---|---|
| int;FP | 7.9% / 9.1% |
| int;FP + FLW | 16.7% / 18.1% |
| int;FP + FLW + bump | 18.4% / 22.2% |
| int;FP + FLW + bump + FSW | 20.1% / 24.0% |
| any 2-wide, one memory op per cycle | 31.1% / 34.5% |

## 7. Compiler and software side

- GCC fork: `bespoke-silicon-group/riscv-gcc`, pinned by `riscv-gnu-toolchain` branch `bsg_custom_git_modules` (GCC 9.2.0). The current tune is `gcc/config/riscv/bsg_vanilla_2020.md`: one CPU unit (`bsg_vanilla_2020_alu`) reserved by every instruction, issue rate 1, remote load latency 32, FP local load 3, `fpu_float` 3.
- Proposed new tune beside it: issue rate 2; split the unit into an integer unit and an FP unit so one of each is scheduled per cycle; instructions that cannot pair reserve both. Emitting the integer instruction first and keeping a pointer bump right behind a load of that pointer need scheduler hooks. **None of this has been prototyped.**
- Flags (`software/mk/Makefile.builddefs:98` already has `-ffast-math`): `-fvariable-expansion-in-unroller --param max-variable-expansions-in-unroller=2` gives three accumulators and works with `#pragma GCC unroll`, which is what `bsg_unroll` expands to (`software/bsg_manycore_lib/bsg_manycore.h:242`); `-falign-loops=16` keeps pairs inside a line (unaligned loops cost roughly 2 points). Tested on stock GCC 13.2 only.

## 8. Plan

Where it stands: the gate of step 1 is passed, as the owner says the data is local (section 9; 8.1 has measurements on this repository's kernels); step 2 is measured as far as this repository allows (8.2); step 3 is written and tested, and waits for synthesis; steps 4 and 5 are not started.

1. **Gate: are the target kernels issue-bound?** No RTL. Run them on today's core with `vanilla_core_profiler` and split cycles into instructions issued versus stalls on DRAM loads. Proceed only if the kernels that matter use local data or can keep about 32 loads in flight.
2. **Compiler and flags.** These help today's core too. Check with the pair counter in `model/` and confirm no regression on single issue.
3. **RTL base: int;FP with fill-time pair detect** (7.7%). Parameter off by default, equivalence regression, directed tests, then synthesis. Gate: no cycle-time loss.
4. **FLW;FP** (14.7%).
5. **Bump, then FSW;FP** (18.8%, 20.4%).

### 8.1 Step 1, measured on the kernels in this repository

`vanilla_core_profiler` on the unmodified core, 16x8 pod, between the kernels' own `print_stat` calls (`tools/prof.sh`, `tools/stats_split.py`). These are small test programs, not the target kernels, which are not in this repository.

| Kernel | Data | Cycles that issue an instruction | Cycles waiting on DRAM | Other stalls |
|---|---|---|---|---|
| `dot_product` (unroll 4, one accumulator) | DMEM | 89% | 0% | 11% (FP result) |
| `kmean` | DRAM | 33% | 40% | 27% (18% FDIV) |
| saxpy, `bsg_attr_remote_ex`, plain | DRAM | 24% | 61% | 6% |
| saxpy, `bsg_attr_noalias_remote_ex`, unrolled, noalias, remote | DRAM | 46% | 36 to 39% | 0% |
| saxpy, `bsg_attr_noalias_ex`, best variant | DRAM | 49% | 30% | 3% |

So with data in DRAM at most half of the cycles are issue slots, even in the tuned saxpy. With dual issue on, `dot_product` issues 64 pairs and takes exactly as many cycles as before: its one accumulator sets the pace.

### 8.2 Step 2, with the group's GCC 9.2

- The fork (`riscv32-unknown-elf-dramfs-gcc` 9.2.0) takes `-funroll-loops`, `-fvariable-expansion-in-unroller --param max-variable-expansions-in-unroller=2` and `-falign-loops=16`.
- Without unrolling there is nothing to pair (1.000 in 6.1). Unrolled code compiled as today gains 1 to 3% from dual issue as it stands; the rest needs the instructions in pair order.

## 9. Open questions for the owner

- Answered (owner, 29 Nov 2026): assume the data of the target FP kernels is in the local scratchpad (DMEM). That passes the gate of step 1, and the local-data numbers of section 6 are the ones that apply.
- Flop or hardened FP regfile? In this repository `regfile` is instantiated without `harden_p`, so it is `regfile_synth` (flops), and `syn/README.md` hardens only the icache and the DMEM. A second write port (FLW;FP) is then a change to `regfile_synth` only. Is that also true of the target flow?
- Should IDIV, AMO, LR, FENCE, the barrier and the cache block operations be allowed as the integer half? They are left out now (`dual_issue_pair.sv`). The review (11.2) sees no conflict with the FP side in them, since their stalls would hold the whole pair, and would add them later, each with tests. MUL stays out: it uses the FPU.
- The mark is in the `lower_sign` slot, as recommended: the icache stays 256x140. Three extra bits per line would save the branch/JAL mask on the read side. The review would keep the slot until synthesis says otherwise: other bits change the macro and do not remove the trace and CSR gating.
- How should the feature be selected? Now it is a build define that sets the default of `vanilla_core`'s `dual_issue_p`. The repository's way for a machine option is a `BSG_MACHINE_*` variable and a parameter passed down from the testbench through the pod and tile modules (about 17 files). The review would keep the define while the feature is off by default, and add the machine parameter before a supported machine depends on it.
- Answered (owner, 29 Nov 2026): the single-tile testbench goes into the repository. It is `testbenches/single_tile`; all of it but the comparison of dual issue on with off, the pair counters and the mutation check works without dual issue.

## 10. Corrections made along the way

- The fetch is a 4-word line with one word muxed out, not two instructions.
- An earlier estimate said the bump needs its own adder. It does not: with the same-pointer rule the idle ALU does it, and FSW is a free partner.
- Numbers for code "as compiled today" were dropped once rescheduling was taken as given. The scripts that produced them (`flw.py`, `flw2.py`, `oracle.py`) are kept only for reference.
- The raw pair bit must not pick the next PC on its own (5.9): with the trace interrupt enabled the FP instruction was skipped. Found by reading, before any RTL.
- An instruction right behind a CSR instruction must not be paired (5.9).
- "Unaligned loops cost roughly 2 points" and the other model numbers stand: the model's timing rules match the RTL (6.1).
- 5.7 asked whether a pair should be able to split, and the first answer was no: on the loops, with local data, it gains nothing. That is true and it missed the point. Issued as a unit, a pair can be slower than no pair, when the first instruction is a load. That was found while FLW;FP was being written, where it is the common case, and then in the base pairing (5.7, 5.10).

## 11. Verification done (base int;FP)

"base" is the RTL at `fe04697c`, "off" and "on" the new RTL with dual issue off and on.

The single-tile testbench and its scripts were kept outside the repository until 29 Nov (the "kit" below) and are now `testbenches/single_tile`. The runs in 11.1 and 11.2 were made with the kit; 11.3 is the testbench as it is in the repository.

### 11.1 On a Mac, 28 and 29 Nov 2026

Verilator 5.055 devel (`dfdf17df5`) built with Clang 23.1.4; basejump_stl `dcd79bba`, HardFloat `5b7d5fe2`.

- **Random programs on one tile**, three ways (base, off, on). A generator makes RV32IMAF programs with many integer;FP pairs, near-pairs that must not pair, FP results feeding pairs at every distance, branches and jumps into the FP half of a pair, loads, stores, AMOs, CSR writes, FDIV, and (two modes) trace and remote interrupts, nested interrupts. Each program runs under 5 to 17 timing conditions (response latency, jitter, reordering, bursts, back-pressure, cold icache, host traffic). Checks: same final state on all three; off identical to base in every output line; on and off send the same requests and write the same values to every register in the same order; same number of trace interrupts. No difference in any run:
  - 28 Nov: 6,000 programs (seeds 1000 to 2499 in four modes), 72,000 runs per simulator, 3.3 million pairs issued.
  - 29 Nov, after the testbench's start-up was moved to the falling clock edge: 10,000 programs (seeds 1 to 2000 in five modes), 4.4 million pairs issued.
  - 29 Nov, with the testbench and the runners changed after the review (11.2): the same 10,000 programs again, 4.4 million pairs issued. The 146 directed cases of 11.2 pass on the changed testbench as well.
- **Mutation check of those tests**: 48 deliberate bugs in the new logic, one at a time. 47 are caught (most by a wrong value, some by the new assertions); the other one cannot change behaviour (a branch as the integer half is masked twice more).
- **Repository regression** (`make regress`, 16x8 pod, 143 tests, 195 simulations): off finishes every simulation at the same time as base; on has the same verdicts (142 pass; `pc_profiler` fails on base as well) and is earlier in 8 simulations.
- **Interrupt tests** (`software/spmd/interrupt_tests`, 33 tests): pass on base, off and on; off has the finish times of base.
- **Simulation-only modules**: with dual issue off, `vanilla_stats.csv`, `vanilla_operation_trace.csv` and `vanilla.log` are byte-identical to base on five programs. With it on, the instruction counts add up and a pair shows as two lines, or two columns in `vanilla.log`.
- New tests: `dual_issue_asm_test` (pairs at each place in a line, either half waiting, store and load halves, x0, a flushed pair, a jump into a pair, DRAM loads returning among pairs) and `trace_dual_issue_test` (one trace interrupt per instruction, each returning to the next one, right after the trace interrupt is enabled). The second fails on a core that pairs behind the CSR instruction. Both also pass with dual issue off, so a build with it on has to show separately that pairs are issued: the profiler's operation trace has two lines in such a cycle (47 cycles in `dual_issue_asm_test` on the 4x2 pod).

### 11.2 Independent review and rerun, 29 Nov 2026

On a Linux machine: Verilator 5.055 devel (`549e2b16a`) built with Clang 23.1.4, and four-state VCS Y-2026.03-SP2 with assertions; the same basejump_stl and HardFloat. Reviewed and run: the RTL and the simulation-only modules exactly as in this branch (the trees of its first two commits, `36d731ba` and `8af29784`), and the tests and this document as they were before the review. What changed afterwards: the trace test checks each return address, and the wording here. The review found no RTL defect. Its two findings are in the test kit (below).

- The kit's own run (300 programs per mode, the mutation check, the model against the RTL) passes there with the Mac's totals.
- **Pod, 4x2**: 16 program images on base, off and on in both simulators, 96 runs: all pass, with the Mac's finish times.
- **`make regress`, 16x8 pod**: 142 of 143 on each variant (`pc_profiler` fails on all three); off has the finish times of base; on is earlier in the same eight tests as on the Mac. Three programs that use newlib (`cmd_args`, `dir_test`, `fhello`) were rebuilt there and have other absolute times than on the Mac, alike in all three variants. **Interrupt tests**: 33 of 33 on each, with the Mac's times.
- **146 more directed cases** (now `testbenches/single_tile/cases.py`), base, off and on in both simulators (876 runs): a remote interrupt in each of 128 consecutive cycles around pairs, each taken once and returning to the recorded `mepc`; the CSR instruction that enables the trace interrupt held in ID by a remote load, with the pair at each place in a line; a cold icache with slow, bursty refills; a line rewritten by the loader under a running core; freezes during a stream of pairs; FDIV and fflags; a credit limit of 1 under back-pressure. Expected FP results and final states hold in all.
- **icache alone** (now `testbenches/icache`) with lines of 2, 4, 8 and 16 words, both simulators: marks, the last word of a line, the enable, read hints across lines, backward branch and JAL targets.
- **Four-state** (the monitor is now `testbenches/single_tile/xcheck.sv`): no X in the fetch PC that is used, the latched `dual` bits, a write enable, the data of a register write or a request. The combinational `dual` is X at the first icache read after the core leaves reset; there `reset_down` selects the PC and ID is cleared.
- **Found in the test kit, not the RTL**: the tile testbench did not give the same cycle counts in Verilator and VCS. 108 of 780 comparisons differ, on base, off and on alike; the architectural results agree in all 780. The review placed the first difference at the testbench's start-up and left the cause open. Its event counters also counted before the first reset, where VCS sees X and Verilator 0. And the kit's runners did not check the simulator's exit status.
- Looked at afterwards, by the author and not by the review: the testbench's preload ended on a rising clock edge for exactly the programs whose cycles differ (3 of the 20 programs of that batch, and 1 of the 146 cases), a race between the testbench and its own clock. The kit was changed: the preload follows the clock, the counters start after the first reset, exit status and stderr are checked. The comparison with VCS was repeated in 11.3.

### 11.3 From the repository, 29 Nov 2026

`testbenches/single_tile` and `testbenches/icache` as they are in this branch: on the Mac with Verilator as in 11.1, and in a second review on the machine of 11.2, with the same Verilator and VCS as there.

- **The two simulators agree.** The 20 programs of the batch in 11.2 under every timing condition, on base, off and on: 780 of 780 comparisons of all that is printed, cycle numbers and counters included. The 146 directed cases agree as well.
- **A defect in the program generator, found by the four-state run.** Under VCS `make test` failed on one random program of 1,500 (`int`, seed 148), on base as on off and on. A random CSR instruction could take `x28` or `x30` as its source register, and the programs did not initialize those two. Verilator's zeros hid it; under VCS `xcheck.sv` stopped the run at the first X written to a register. `xinit.py` shows it on that seed too, but `make test` runs it on 20 other programs. The programs now initialize both registers. This was a fault of the generated programs, not of the core. Random programs of before this change (11.1, 11.2 and the kit) differ from the ones below by these two instructions.
- **`make test REF=fe04697c`**, with that change: 300 random programs per mode, the 146 directed cases and zeros against random initial values pass in both simulators, with the same totals on the Mac and in the review (cycles on base and off, then on: `plain` 27,402,896 and 27,296,097; `irq` 19,744,603 and 19,567,513; `nest` 7,379,534 and 7,327,323; `far` 27,303,205 and 27,194,663; `int` 26,596,307 and 26,601,121). Before the change, the first 300 seeds per mode gave exactly the totals and pair counters of the kit.
- The directed cases have the inputs of the first review, byte for byte; 8,976 pairs are issued in them.
- With the changed generator, on the Mac: 10,000 random programs (2,000 per mode) with no difference between base, off and on and 4,346,670 pairs issued; and zeros against random initial values on all 1,500 programs of `make test`, with no difference in 175,500 runs.
- `make mutants`: 47 of 48 caught, before and after the generator change (Verilator).
- `testbenches/icache`: lines of 2, 4, 8 and 16 words pass in both simulators. With one more pattern than in the first review (a word with bit 31 set that is not the first of a pair) it notices 9 of 9 bugs put into the icache and the pair rule; without it, 8.
- The pod images (16 on base, off and on, in both simulators) and the interrupt tests (33 on each) pass with the times of 11.1 and 11.2; the new `trace_dual_issue_test` finishes at 606000 everywhere.
- The checks reject what they should: a simulator that exits with 7, one that prints an error or a fatal message after the finish, a wrong FP result, a return to a wrong address. They accept a reference that prints the lines of one cycle in another order. The second review found two launchers that could still pass a failed run (the icache Makefile, and the pod script kept outside the repository); both are fixed.
- The model against the RTL (6.1), on the simulators built here: equal in all 360 comparisons.

Not covered: synthesis; more than one pod; a whole tile with lines of other than 4 words (the icache alone was checked).

### 11.4 The first instruction leaves by itself (5.10), 29 Nov 2026

On the Mac, with the tools of 11.1. Nobody else has reviewed or run this, and it has not run in a four-state simulator.

- **With dual issue off nothing changed**: in `make test REF=fe04697c` off prints what base prints, with the totals of 11.3, and the regression and the interrupt tests have the finish times of base (below).
- **`make test REF=fe04697c`**: 300 random programs per mode, the directed cases and zeros against random initial values pass. Cycles with dual issue on, before and now: `plain` 27,296,097 and 27,275,843; `irq` 19,567,513 and 19,566,647; `nest` 7,327,323 and 7,321,700; `far` 27,194,663 and 27,179,596; `int` 26,601,121 both.
- **10,000 random programs** (2,000 per mode): no difference between base, off and on. 4,321,311 pairs; in 1,617,620 of them the first instruction left ID by itself, and 25,351 times an interrupt was taken between the two.
- **Zeros against random initial values** on the 1,500 programs of `make test`: no difference in 117,000 runs.
- **Two more directed cases** (148): the program of 5.7 with its data in the DRAM and in DMEM. They also fail if dual issue on takes more cycles than off.
- **Mutation check**: 57 bugs, 9 of them in the new logic. 56 are caught; the other one is the one of 11.1. Seven of the nine change what a program computes or make it hang. Two only make the first instruction wait for the second again, and the two new directed cases catch those by their cycles.
- **`make regress`, 16x8 pod**: 143 tests on base, off and on, with the same verdicts. Off has the finish times of base in all 195 simulations. On has the times it had when the pair was issued as a unit, in all 195: none of these programs has the case of 5.7.
- **Interrupt tests**: 33 of 33 on each, with the finish times they had.
- **Simulation-only modules**: with dual issue off, `vanilla_stats.csv`, `vanilla_operation_trace.csv` and `vanilla.log` are byte-identical to base on five programs. With it on, the profiler counts the instructions it counts with it off (94 counters in `dot_product`; the same 326 instruction lines of the operation trace in `dual_issue_asm_test`). One thing had to change in them: when the first instruction has left, a stall belongs to the PC of the FP instruction. A second was found later, in review: the scoreboard tracker of the bubble classifier recorded a load that left ID ahead of its partner only when the partner left, sometimes after the load's response had come back, and later stalls were then charged to the DRAM. It now records an instruction in the cycle in which it leaves ID, and the classifier stops looking at the registers of the first instruction once it has left.
- The loops of 6.1 on this RTL: the cycles of 6.1 in all 240 cases with local data, and with the data in the DRAM the cycles of the RTL before in all 212.

Not covered, beyond the list above: VCS (`xcheck.sv` watches the new flop, but has not run), a second review, synthesis.

## 12. Where things are

In the repository (branch `dual-issue`):
- RTL: `v/vanilla_bean/{dual_issue_pair,icache,vanilla_core,bsg_vanilla_pkg}.sv`, `bsg_vanilla_defines.svh`.
- Simulation: `testbenches/common/v/vanilla_core_{profiler,trace,pc_histogram}.sv`, `vanilla_exe_bubble_classifier.sv`.
- Tests on a pod: `software/spmd/dual_issue_asm_test`, `software/spmd/interrupt_tests/trace_dual_issue_test.S`.
- Single-tile testbench: `testbenches/single_tile` (see its `README.md`): the testbench, the program generator, the random, directed and initial-value checks, the comparison of dual issue on with off, the pair counters and the mutation check.
- icache unit test: `testbenches/icache`.
- Build a machine with dual issue on: `make VERILATOR="verilator +define+BSG_VANILLA_DUAL_ISSUE=1" ...` in `machines/` (`VCS="vcs +define+..."` for VCS).

Kept outside the repository, with review package 00000134 and the ones after it:
- `perf/`: `loops.py` (model versus RTL, on the single-tile testbench), `model_corpus.py`, `split_study.py`, `corpus/` (kernels built with the group's GCC 9.2).
- `pod/`: scripts that build the 4x2 pod three ways and run 16 prebuilt program images.
- `synth/`: a synthesis request for one core, three ways (before the change, dual issue off, on), with all source files in it.
- The reviewer's report and its evidence.

The profiler scripts behind 8.1 (`prof.sh`, `stats_split.py`) and the scripts that ran the regressions three ways are not kept anywhere but on the machine that ran them.
