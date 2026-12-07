# Dual-issue vanilla core: handoff

This file carries over a design conversation so that work can continue inside the `bsg_manycore` repository. Read it fully before proposing or writing anything. It is meant to live at `docs/dual_issue/HANDOFF.md`, with the model in `docs/dual_issue/model/`. Unprefixed line numbers such as `:1625` refer to `v/vanilla_bean/vanilla_core.sv` at commit `fe04697c` (28 Nov 2026), before any dual-issue change; re-check them if the tree has moved.

Sections 1 and 3 to 7 are the original design. Sections 2 and 8 to 12 were updated on 29 Nov 2026, after the base int;FP pairing was written and tested, and again after two independent reviews (11.2, 11.3); 5.9 says where the RTL differs from the design. 5.10 and 11.4 came after that, with a change to how the two instructions of a pair leave ID, and then FLW;FP (5.11, 6.2, 11.5). The rebase onto #804, a second review, synthesis and the 16x8 regression, all of 5 Dec 2026, are in 11.6 to 11.8. FSW;FP (level 3, 6 Dec 2026) is in 5.12, 6.3 and 11.9, and the pointer bump (level 4, the same day) in 5.13, 6.4 and 11.10.

## 1. Goal

Make the vanilla core (`v/vanilla_bean/`) a dual-issue in-order processor, starting with the simplest variant: one integer-lane instruction and one FP instruction issue in the same cycle. The owner's four goals, in his words: minimize source code changes, get the expected performance benefit, minimize area and cycle-time penalty, keep the code readable and easy to understand.

## 2. Status

Done
- The code reading in section 4 was checked against the RTL at `fe04697c`: line references and latencies are right.
- **Base int;FP pairing is in RTL** (5.2, 5.3, 5.9), off by default. It is turned on by building with `+define+BSG_VANILLA_DUAL_ISSUE=1`. Changed: `vanilla_core.sv`, `icache.sv`, `bsg_vanilla_pkg.sv`, `bsg_vanilla_defines.svh` (+202 -44 lines) and the new `dual_issue_pair.sv` (62 lines).
- **The first instruction of a pair does not wait for the second** (5.7, 5.10): it leaves ID by itself when only the FP instruction has to wait. One flop, and 66 lines added and 17 removed in `vanilla_core.sv`. Tested as in 11.4; not reviewed yet.
- **FLW;FP pairing is in RTL** (5.4, 5.11), as level 2 of the same switch (`+define+BSG_VANILLA_DUAL_ISSUE=2`); level 1 is the base pairing alone. It adds 178 lines and removes 33 in `vanilla_core.sv`, `dual_issue_pair.sv`, `icache.sv`, `regfile.sv`, `regfile_synth.sv`, `scoreboard.sv` and the defines. It is tested (11.5; again after the rebase onto the FP write-order fix of #804, 11.6, and after a second review, 11.7) and measured (6.2).
- **FSW;FP pairing is in RTL** (5.6, 5.12), as level 3 (`+define+BSG_VANILLA_DUAL_ISSUE=3`): an FSW and the FP instruction after it, if that one is not an FMA. No flop and no port: the FSW reads what it stores through the FP regfile's third read port. It adds 39 lines and removes 14 in `vanilla_core.sv`, `dual_issue_pair.sv`, `icache.sv` and the defines. Tested (11.9) and measured (6.3).
- **Pointer bumps are in RTL** (5.5, 5.13), as level 4 (`+define+BSG_VANILLA_DUAL_ISSUE=4`): an FLW or FSW and the ADDI right behind it on the same base register go through EXE, MEM and WB as one entry. About 20 flops: the load's FP destination gets a field of its own in EXE and MEM. It adds 88 lines and removes 27 in `vanilla_core.sv`, `bsg_vanilla_pkg.sv`, `dual_issue_pair.sv`, `icache.sv` and the defines. Tested (11.10) and measured (6.4).
- It is tested in simulation, on and off, and was reviewed independently (section 11). With it off, every regression and random run was cycle for cycle what it was before, and the synthesized core has master's area and slack within the noise of the flow (11.8); the netlists have not been compared.
- **Synthesized** (11.8): Design Compiler, the core alone, one run per build at 825 ps. Level 2 adds 8.6% to the standard-cell area of level 1 (9.6% to master's), four fifths of it in the FP regfile, and leaves the worst path where level 1 has it: the icache fetch loop, with 10 to 12 ps less slack than on master. Level 3 adds 0.8% to level 2 and level 4 about 1.6% to level 3, and their worst path is the same loop, within the noise of the flow (11.9, 11.10).
- The model was checked against the RTL: same cycles per iteration on every loop tried (6.1).
- Plan steps 1 and 2 were measured as far as this repository allows (8.1, 8.2).
- Simulation-only modules count both the EXE and the FP_EXE instruction of a cycle: profiler, stall classifier, PC histogram, tracer.
- Tests added: `software/spmd/dual_issue_asm_test`, `software/spmd/interrupt_tests/trace_dual_issue_test.S`, the single-tile testbench with its random and directed programs (`testbenches/single_tile`) and the icache unit test (`testbenches/icache`).

Not done
- **Cycle time.** With dual issue on, the core's worst path, the icache fetch loop, has 10 to 12 ps less slack than on master (11.8), so the gate "no cycle-time loss" is not passed. That loss comes with level 1. The tile and the hardened regfile have not been synthesized.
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

Built: see 5.11 for what the RTL does. It differs from the first point below in that FDIV results stay on the port of the loads.

- Second write port on the FP regfile: loads (FLW_WB, remote FLW response) on one port, FPU results (`fpu_float`, FDIV/FSQRT) on the other. This also means a forced remote FLW response no longer has to stall for an FPU result.
- FP operand forwarding muxes (`:548-570`) go from 2:1 to 3:1 with three more compares.
- Float scoreboard needs a second destination check (the FLW's rd and the FP op's rd).
- Four 5-bit compares in pair detect (at fill).
- Decide first whether the target flow uses the flop regfile or the hardened one; the hardened one needs a new macro.
- From the review of the base step (11.2). What stands in the way is the single write port, the single destination check and the single clear port of the scoreboard, not the pair rule. Within a pair, the FP op must not read the FLW's destination (compare each source it really reads) nor write it. A remote FLW response and an FDIV result can then clear two scoreboard entries in one cycle. The local-load and the FPU write-back need their own valid and write handling through forced responses and stalls. Look again at FSW, which has no forwarding. The assertion that the first half writes no FP register has to change.

### 5.5 Bump: ADDI on the same pointer rides with FLW/FSW

Built as level 4: see 5.13.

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

Built as level 3: see 5.12.

- The FSW borrows the FP regfile read port that a two-operand FP op leaves idle: a 5-bit mux on the third read address and a 33-bit mux ahead of the FSW un-recoder (`:578`). Keep the strict FSW stall rule (`stall_bypass_int_frs2`). FMA partners would need a fourth read port; not worth it.

### 5.7 Hazard to watch

A pair issues as a unit. An FLW paired with an FP op that is waiting on an earlier result is held back too, and its load-to-use delay starts later. Add a profiler counter for "pair stalled with one half ready" and decide from data whether to let a pair split in ID (older half issues alone, FP op stays). Splitting was not designed.

For the base int;FP pairing, splitting is worth nothing on the corpus (`perf/split_study.py`, the model's rules with this one change, group's GCC 9.2): 5% of the pairs (retuned flags) to 17% (unrolling only) wait for their FP half with the integer half ready, but the loops take the same number of cycles when such pairs may split, 649 and 676. The FP chain sets the pace, not the integer half. Look again with FLW;FP, where the half that is held back is a load.

**It does not take FLW;FP.** In the base pairing the first instruction can be a load too, and an FP instruction that waits for an FP load then holds it back. `flw f8; lw x10; fadd.s f1,f1,f8; add x11,x11,x10`, 64 times on one tile: 409 cycles with dual issue off, 472 with the pair issued as a unit. With the data in the DRAM (response latency 30) it is 2520 against 4696, because the two loads follow one another instead of being on their way together. So a pair could be slower than no pair. On the loops of 6.1 and in the repository's regression this never shows: there the first instruction of a pair is a pointer bump or a counter, and nothing waits for those. The split was built after all (5.10). It is small, and with it the first instruction of a pair leaves ID exactly when it would have left alone.

**With FLW;FP it would have been the common case.** The FP instruction that fits behind an FLW is the one that uses the FLW before, and that one waits. FLW;FP was first written on pairs that leave as a unit, and measured (the numbers are from that RTL): `flw A; flw B; fadd ..A; fadd ..B` took 7 cycles for 5 with local data; unrolled loops with their data in the DRAM took 20 to 26% more cycles than at level 1, and three programs of the 16x8 regression finished 2 to 4% later, because their loads followed one another. A counter that stopped pairing FLWs after an FLW from the DRAM kept the DRAM case away and nothing else. With 5.10 none of this is left, and the counter is gone (6.2).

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
- **What this does not remove.** A load response from the network that is not forced is written in a cycle in which nothing else writes: an empty WB for an integer load, a cycle without an FPU result for an FLW. Pairs leave fewer such cycles, because the FP instruction no longer leaves an empty slot in the integer lane and its result can come a cycle earlier. So a program with loads from the network can take a cycle or two more with dual issue on, though no pair waits in ID longer than its instructions would have (6.2, 11.5). For FLWs, level 2 removes it (5.11).
- In cycles: the programs of 5.7 take what they take with dual issue off, 409 and 2520. The loops of 6.1 take exactly what they took: 452 cases (15 loops in four orders from four corpora, with local data and with their data in the DRAM), none different. The regression: 11.4.

### 5.11 As built (FLW;FP)

Level 2 of the switch. An FLW and the FP instruction after it go into ID together like any other pair: the FLW goes down EXE, MEM and FLW_WB, the FP instruction down FP_EXE, FPU1 and FPU2. When they leave ID together, both reach the FP regfile in the same cycle, which is what most of the rest is about.

- **The rule** (`dual_issue_pair.sv`, parameter `flw_p`). The FP instruction must not read what the FLW loads, in any of the operands it has, nor write it. Four 5-bit compares per pair of words, made when the line is written; `rs3` counts only for the four FMAs, as bits 31:27 of the other operations are part of the opcode.
- **A second write port on the FP regfile, for the result of the FPU.** Loads (the FLW in FLW_WB, a response from the network) and FDIV results keep the first port, with the priority they had among themselves. So an FLW and the FP instruction issued with it write in the same cycle. Two more things follow. A response never waits for an FPU result: one that is not forced no longer waits for a cycle in which the FPU writes nothing, only for an FLW in FLW_WB, and a forced one is written beside the FPU's result. Waiting for the FPU costs cycles with loads from the DRAM at level 1 (6.2). An FDIV result does not wait for one either: it is written through the first port beside the FPU's result, and `fcsr`, which accrues flags by OR, takes the OR of the two sets of flags. It still waits for an FPU result for its own register, which is older and is written first, so that every register is written in the order of single issue. As with one port, nothing bounds its wait while the first port is busy in every cycle (FLWs from DMEM, forced responses); such traffic ends, as an instruction that needs the FDIV result stops the issue behind it. What stays: one scoreboard clear per cycle (FPU results clear nothing), so the scoreboard keeps its single clear port.
- **A forced response that finds an FLW in FLW_WB** goes into FLW_WB itself and is written in the next cycle, while the FLW is written now; an FLW in MEM waits for that cycle (`stall_remote_flw_wb`). That is the write-order fix of #804 (section 9), onto which this branch is rebased. Where FPU2 shares the port (off and level 1), a forced response does the same behind an FPU result, and an instruction in FPU1 waits too. At level 2 only an FLW in MEM asks for that cycle's stall; an instruction in FPU1 waits only because the stall, as `stall_all`, holds it too. The FPU's result is written in the cycle in which it arrives. (Before the rebase the FLW in FLW_WB waited instead, and the pipeline and the FPU's result with it: the bug of section 9, at level 2.)
- **Two writes to one register in a cycle**: the first port wins (`regfile_synth`), as the load did when there was one port. With nothing held at either port, the only way left is a load response written beside an older FPU result for the same register, and then the response is the younger value and has to stay: a pending load keeps younger FP writers of its register in ID. An FLW from DMEM and an FPU result reach the ports in the same cycle only if they left ID together, and the pair rule keeps them off one register. A counter watches for it (34 in `dual_cov.sv`); it has stayed at 0 (11.6). An assertion checks that the first port then has a load response, and `testbenches/regfile` checks that the first port wins. Before the rebase the other order happened three times in the 10,000 random programs of 11.5: an FLW held in FLW_WB while the FPU already showed the younger result, which it showed again after the stall.
- **Forwarding**: what the second port writes is forwarded to the FP instruction in ID in front of what was read, by one more 2:1 mux per operand and three more compares. FSW needs nothing new: it already waits for each producer by pipeline stage, whatever port it writes through.
- **Other uses of the second port**, in the cycles in which the FPU writes nothing, were measured and left out. In those cycles the first port almost never has anything waiting: a load response waited for it in 3,480 of 90.5 million cycles of random programs at level 2, and never in the loops of 6.2, whose data is either all in DMEM (no responses) or all in the DRAM (no FLWs from DMEM). Taking a load through the second port would need a second recoder, a mux on that port's write-data and forwarding path, a rule for two loads to one register, and a second scoreboard clear port.
- **Scoreboard**: with an FLW pair in ID there are two FP destinations. The FLW's is checked on a fourth source port of the scoreboard, since a destination and a source wait for the same things there. The FLW must wait for its own destination and for nothing that the FP instruction waits for (5.10), so `scoreboard.sv` shows the dependency of each source port by itself, and the port is switched off once the FLW has left: the load that its register then waits for is its own.
- **`regfile_synth`** has a parameter for the number of write ports. The hardened regfile has one, and level 2 with it stops at elaboration (`$fatal`): VCS stops there, Design Compiler reports the error and leaves the regfile unelaborated, so the design does not link, and Verilator stops unless it runs with `-Wno-fatal`, in which case a check at the start of simulation does (section 9).
- **Nothing decides when FLWs are paired.** A paired FLW leaves ID when it would have left alone (5.10), so it does not matter where the data is, and the pair rule is all there is.
- Assertions: the integer half of a pair may now write an FP register if it is a load and the FP half neither reads nor writes that register, and two writes to one FP register in a cycle must have a load response on the first port (both under `BSG_HIDE_FROM_SYNTHESIS`). The check that FLW_WB and FPU2 never both have a result for the port is for off and level 1.
- Simulation: the tracer shows the result of the FPU first, where it always was, and a write of the first port in the same cycle behind it (it wins on one register); the trace parser reads both. The profiler's bubble classifier charges the wait of an FLW pair for the FLW's own destination to what that register waits for.

### 5.12 As built (FSW;FP)

Level 3 of the switch. An FSW and the FP instruction after it go into ID together: the FSW goes down EXE and MEM like any store, the FP instruction down FP_EXE, FPU1 and FPU2.

- **The rule** (`dual_issue_pair.sv`, parameter `fsw_p`): the FP instruction is not an FMA. There is no rule on registers: the FSW writes none, and it has read what it stores before the FP instruction can write that register.
- **The third read port.** A lone FSW reads what it stores through the second read port of the FP regfile, like the `rs2` of an FP instruction. The first of a pair reads it through the third, which only the FMAs use: one more input on the third port's address mux (the FSW's `rs2`), one more term in that port's read enable, and a 33-bit mux in front of the conversion from the regfile's format (`frs2_to_fn`).
- **What the FSW waits for.** Nothing is forwarded to an FSW: it waits until what it stores is in the regfile. The integer side of ID checks most of that, for a lone FSW too (`stall_bypass_int_frs2`, and a register that the scoreboard clears in this cycle). Two waits were on the FP side, through the FP view of ID, which holds the FP instruction when the FSW is the first of a pair: a load from the network or an FDIV result on its way (the FP scoreboard), and an FLW from DMEM in EXE. The first now uses the fourth source port of the FP scoreboard, which checks the FLW's destination at level 2 (only one of the two can be the first instruction), and the second is one more term in `stall_depend_local_load_int`. Without either, the FSW stores what the register held before (mutants `fsw_sb` and `fsw_local`, 11.9).
- As an FLW does (5.10), an FSW that can go leaves ID by itself while its FP instruction waits.
- **Cost**: no flop and no port. Two 5-bit 2:1 muxes (the third read address, the register on the scoreboard's fourth port), a 33-bit 2:1 mux and a few gates; 26 lines added and 10 removed in `vanilla_core.sv`.
- Assertions: an FSW is the first of a pair only at level 3, and never in front of an FMA.
- Simulation: the bubble classifier charges the wait of an FSW in front for what it stores to what that register waits for.

### 5.13 As built (pointer bump)

Level 4 of the switch. An FLW or FSW and the ADDI right behind it on the same base register go into ID together and leave it together, as one entry in EXE, MEM and WB.

- **The rule** (`dual_issue_pair.sv`, parameter `bump_p`): the first is an FLW or FSW, the second an ADDI whose `rs1` is the base register of the first. The ADDI may write any register, x0 too. Only FLW and FSW: an LW and its ADDI would both write the integer regfile, which has one write port.
- **EXE**: `instruction` is the ADDI, so the ALU runs it unchanged, on the operand from which the LSU computes the address; `decode` is the load or store's, with `write_rd` set for the ADDI. The load's destination moves into a field of its own (`load_rd`), which the LSU (the register of a remote load), the FP scoreboard (an FLW from the network) and the FP checks against EXE use. MEM has the FLW's destination in a field of its own too (`frd_addr`), for FLW_WB and the FP checks against MEM. These and the ADDI's immediate in ID are the 20 flops.
- **The ADDI's result** goes to WB like any ALU result, and is forwarded from EXE, MEM and WB. Two places took a load in EXE that writes `rd` for an integer load: the remote load that scores the integer scoreboard, and the wait of an instruction that needs the result of a DMEM load; both leave a bump out. A remote load or store leaves a bubble in MEM, and a DMEM load puts its data in MEM's result: in a bump, MEM keeps the ADDI's result instead.
- **ID**: the integer scoreboard checks the ADDI's destination (a load from the network or an IDIV on its way to it). The FLW's destination is checked on the FP scoreboard's fourth source port, as at level 2, and what an FSW stores as at level 3; an FSW reads it through the third read port.
- **The two never split** (5.10): the FP side of ID has nothing to wait for, as the ADDI reads only the base register of the load or store. So the pair also waits for the ADDI's destination, where single issue would have let the load or store go first: an ADDI that writes a register with a load on its way to it. A bump of the load's own pointer never does, as the load waits for that register anyway.
- Assertions: a bump is an FLW or FSW and an ADDI on its base register, which leave ID together.
- Simulation: the tracer shows the ADDI, with its integer write, in the integer column and the load or store in the FP column; the profiler counts both and traces the ADDI one word after the load or store; the PC histogram counts the ADDI's PC; the bubble classifier charges a bump's wait for the ADDI's destination to what that register waits for.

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

### 6.2 FLW;FP on the RTL

`loops.py` with a third machine (level 2) and a fourth order, the model's best order for int;FP and FLW;FP. The model here is the one in which the first instruction of a pair does not wait for the second (5.10).

- **Model and RTL give the same cycles per iteration in every case**: 4 corpora x 15 loops x 4 orders x 3 machines, 720 comparisons, no difference.
- Measured on the RTL, sum over the 15 loops with local data, each machine on its best order:

| Corpus | Single issue | int;FP | with FLW;FP | Speedup, level 1 | Speedup, level 2 |
|---|---|---|---|---|---|
| stock GCC 13.2, retuned flags | 499 | 469 | 430 | 1.064 | 1.160 |
| group's GCC 9.2, flags as in the repo today (no unrolling) | 160 | 160 | 159 | 1.000 | 1.006 |
| group's GCC 9.2, `-funroll-loops` | 514 | 486 | 460 | 1.058 | 1.117 |
| group's GCC 9.2, `-funroll-loops` and variable expansion | 497 | 458 | 411 | 1.085 | 1.209 |

- Code as compiled, not reordered, local data (same corpora, cycles at level 0, 1, 2): 506, 490, 489; 160, 160, 160; 518, 512, 506; 501, 487, 475. In none of the 240 cases (a loop in one of the four orders) is level 2 slower than level 1, or level 1 slower than single issue.
- **The same loops with their data in the DRAM** (`loops_dram.py`: the pointers moved to the DRAM, response latency 30). Cycles per iteration summed over the loops that can be moved, as compiled:

| Corpus | Loops | Single issue | Level 1 | Level 2 |
|---|---|---|---|---|
| stock GCC 13.2, retuned flags | 13 | 1351 | 1350 | 1324 |
| group's GCC 9.2, flags as in the repo today | 10 | 386 | 386 | 386 |
| group's GCC 9.2, `-funroll-loops` | 15 | 1950 | 1948 | 1921 |
| group's GCC 9.2, `-funroll-loops` and variable expansion | 15 | 1520 | 1519 | 1482 |

  In all 212 cases (all four orders) level 2 takes at most the cycles of level 1, and fewer in 123. That is the second write port. With one port, a response from the DRAM waits for a cycle in which the FPU writes nothing, or, once it is forced and finds an FPU result at the port, for a cycle in FLW_WB; with two it is written beside that result. Level 1 takes one cycle per iteration more than single issue in 4 of the cases, for the same reason: the pair moves an FPU result into the cycle in which a response would have been written. (Measured again after the rebase onto #804. That changed only the last row of the table, from 1526 and 1523, and the cases in which level 1 is slower, from 7; level 2 is the same in every case.)
- A stream of 64 FLWs and 64 FADDs on one tile, cycles for the whole program at level 1 and level 2:

| Data | Order | Level 1 | Level 2 |
|---|---|---|---|
| local | `flw k+2; fadd ..k` (each FADD uses the load two pairs back) | 229 | 186 |
| local | `flw k+1; fadd ..k` (the load one pair back) | 229 | 229 |
| local | `flw k; flw k+1; fadd ..k; fadd ..k+1` | 257 | 257 |
| DRAM | `flw k+2; fadd ..k` | 910 | 910 |
| DRAM | `flw k+1; fadd ..k` | 1274 | 1274 |
| DRAM | `flw k; flw k+1; fadd ..k; fadd ..k+1` | 1302 | 1302 |
| two from DMEM, two from the DRAM in turn | `flw k+1; fadd ..k` | 762 | 762 |

  A pair gains where its FP instruction has what it needs; where the FP instruction waits, the FLW goes ahead and the cycles are those of level 1.
- **`make regress` on the 16x8 pod**, level 2 against level 1 (197 simulations, 11.8): the same verdicts, 192 finish at the same time and 5 earlier, none later. Earlier: `flw_write_order_asm_test` by 4.3% (its cases 3 and 4 are for level 2), `kmean` by 1.1%, `dual_issue_asm_test` by 0.6%, `bsg_attr_noalias_remote_ex` by 0.10% and `bsg_attr_noalias_ex` by 0.05%; `kmean` and the last two have their data in the DRAM. Before the rebase onto #804 (195 simulations) the last four were earlier by about as much.

### 6.3 FSW;FP on the RTL

`loops.py` with a fourth machine (level 3) and a fifth order, the model's best order for level 3; the other four orders are chosen as in 6.2.

- **Model and RTL give the same cycles per iteration in every case**: 4 corpora x 15 loops x 5 orders x 4 machines, 1,200 comparisons, no difference. Off, level 1 and level 2 take the cycles of 6.2.
- Measured on the RTL, sum over the 15 loops with local data, each machine on its best order:

| Corpus | Single issue | Level 1 | Level 2 | Level 3 | Speedup, level 3 | Level 3 against level 2 |
|---|---|---|---|---|---|---|
| stock GCC 13.2, retuned flags | 499 | 469 | 430 | 421 | 1.185 | -2.1% |
| group's GCC 9.2, flags as in the repo today (no unrolling) | 160 | 160 | 159 | 159 | 1.006 | 0 |
| group's GCC 9.2, `-funroll-loops` | 514 | 486 | 460 | 452 | 1.137 | -1.7% |
| group's GCC 9.2, `-funroll-loops` and variable expansion | 497 | 458 | 411 | 403 | 1.233 | -1.9% |

- Code as compiled: level 3 takes the cycles of level 2 but for one cycle in one corpus (488 against 489). With the data in the DRAM: the cycles of level 2 as compiled and in the best order of each loop; in the orders made for pairs, a few cycles fewer.
- **The bump** (5.5), in the model only, with the rule the hardware would have (the ADDI bumps the pointer of the FLW or FSW in front of it), on all loops of the corpora: on top of level 3 it takes 0.4 to 1.6% fewer cycles where the compiler's registers and the order of the memory operations are kept, and 1.6 to 3.2% fewer where the compiler may also move a pointer bump over the loads and stores of that pointer and change their offsets. With the registers kept, an ADDI after an FLW alone gives 0.1 to 0.7%: most of the gain is a bump right after the last store through an output pointer (FSW;ADDI), which needs the read path of level 3. The estimates for the bump in section 6 assume that the compiler moves bumps.
- **`make regress` on the 16x8 pod**, level 3 against level 2: the same verdicts and the same finish times, but for `dual_issue_asm_test`, which has the cases of level 3 (11.9). As GCC orders code today, these programs give level 3 nothing to pair that changes their time.

### 6.4 Pointer bumps on the RTL

`loops.py` with a fifth machine (level 4) and a sixth order, the model's best order for level 4 (the hardware's rule: the ADDI is on the base register of the FLW or FSW in front of it; the other five orders are chosen as in 6.3).

- **Model and RTL give the same cycles per iteration in every case**: 4 corpora x 15 loops x 6 orders x 5 machines, 1,800 comparisons, no difference. Off and levels 1 to 3 take the cycles of 6.3.
- Measured on the RTL, sum over the 15 loops with local data, each machine on its best order:

| Corpus | Single issue | Level 2 | Level 3 | Level 4 | Speedup, level 4 | Level 4 against level 3 |
|---|---|---|---|---|---|---|
| stock GCC 13.2, retuned flags | 499 | 430 | 421 | 417 | 1.197 | -1.0% |
| group's GCC 9.2, flags as in the repo today (no unrolling) | 160 | 159 | 159 | 159 | 1.006 | 0 |
| group's GCC 9.2, `-funroll-loops` | 514 | 460 | 452 | 443 | 1.160 | -2.0% |
| group's GCC 9.2, `-funroll-loops` and variable expansion | 497 | 411 | 403 | 394 | 1.261 | -2.2% |

- Code as compiled: 506 to 504 and 475 to 473 cycles in the unrolled corpora (some FLWs are already followed by the bump of their pointer), the same in the other two. With the data in the DRAM: the cycles of level 3, within a cycle, as compiled and in the best order of each loop.
- These orders keep the compiler's registers and the order of its memory operations. A compiler that may also move a pointer bump over the loads and stores of that pointer (and change their offsets) gets more from it (6.3).
- **`make regress` on the 16x8 pod**, level 4 against level 3: the same verdicts; 190 finish at the same time and 6 earlier, `asm_memcpy_dram` by 8.1%, `float_math` by 1.4%, `float_vector` by 0.39%, `float_logf` by 0.32% and two by less than 0.1%; `dual_issue_asm_test`, which has the cases of level 4, later. Unlike level 3, level 4 gains on code as GCC (or a hand-written loop) orders it: an FLW or FSW is often followed by the bump of its pointer.

## 7. Compiler and software side

- GCC fork: `bespoke-silicon-group/riscv-gcc`, pinned by `riscv-gnu-toolchain` branch `bsg_custom_git_modules` (GCC 9.2.0). The current tune is `gcc/config/riscv/bsg_vanilla_2020.md`: one CPU unit (`bsg_vanilla_2020_alu`) reserved by every instruction, issue rate 1, remote load latency 32, FP local load 3, `fpu_float` 3.
- Proposed new tune beside it: issue rate 2; split the unit into an integer unit and an FP unit so one of each is scheduled per cycle; instructions that cannot pair reserve both. Emitting the integer instruction first and keeping a pointer bump right behind a load of that pointer need scheduler hooks. **None of this has been prototyped.**
- For FLW;FP (6.2): the FP instruction behind an FLW gains a cycle when what it reads is there, so it should use a load from two pairs back, not the one in front of it. If it has to wait, nothing is lost against level 1, as the FLW does not wait with it.
- Flags (`software/mk/Makefile.builddefs:98` already has `-ffast-math`): `-fvariable-expansion-in-unroller --param max-variable-expansions-in-unroller=2` gives three accumulators and works with `#pragma GCC unroll`, which is what `bsg_unroll` expands to (`software/bsg_manycore_lib/bsg_manycore.h:242`); `-falign-loops=16` keeps pairs inside a line (unaligned loops cost roughly 2 points). Tested on stock GCC 13.2 only.

## 8. Plan

Where it stands: the gate of step 1 is passed, as the owner says the data is local (section 9; 8.1 has measurements on this repository's kernels); step 2 is measured as far as this repository allows (8.2); steps 3 and 4 are written, tested, reviewed and synthesized (11.7, 11.8); step 5 is written, tested and synthesized: FSW;FP (5.12, 6.3, 11.9) and the pointer bump (5.13, 6.4, 11.10).

1. **Gate: are the target kernels issue-bound?** No RTL. Run them on today's core with `vanilla_core_profiler` and split cycles into instructions issued versus stalls on DRAM loads. Proceed only if the kernels that matter use local data or can keep about 32 loads in flight.
2. **Compiler and flags.** These help today's core too. Check with the pair counter in `model/` and confirm no regression on single issue.
3. **RTL base: int;FP with fill-time pair detect** (7.7%). Parameter off by default, equivalence regression, directed tests, then synthesis. Gate: no cycle-time loss.
4. **FLW;FP** (14.7%).
5. **FSW;FP, then the bump** (model: 18.8% and 20.4% with both, section 6). FSW;FP came first, as level 3: it needs no port and gains without help from the compiler; the bump, level 4, gains most where the compiler moves pointer bumps (6.3, 6.4).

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
- Flop or hardened FP regfile? In this repository `regfile` is instantiated without `harden_p`, so it is `regfile_synth` (flops), and `syn/README.md` hardens only the icache and the DMEM. A second write port (FLW;FP) is then a change to `regfile_synth` only, and that is how level 2 is built. Is that also true of the target flow? With a hardened FP regfile level 2 needs a macro with two write ports.
- Should IDIV, AMO, LR, FENCE, the barrier and the cache block operations be allowed as the integer half? They are left out now (`dual_issue_pair.sv`). The review (11.2) sees no conflict with the FP side in them, since their stalls would hold the whole pair, and would add them later, each with tests. MUL stays out: it uses the FPU.
- The mark is in the `lower_sign` slot, as recommended: the icache stays 256x140. Three extra bits per line would save the branch/JAL mask on the read side. The review would keep the slot until synthesis says otherwise: other bits change the macro and do not remove the trace and CSR gating.
- How should the feature be selected? Now it is a build define that sets the default of `vanilla_core`'s `dual_issue_p`. The repository's way for a machine option is a `BSG_MACHINE_*` variable and a parameter passed down from the testbench through the pod and tile modules (about 17 files). The review would keep the define while the feature is off by default, and add the machine parameter before a supported machine depends on it.
- Answered (owner, 29 Nov 2026): the single-tile testbench goes into the repository. It is `testbenches/single_tile`; all of it but the comparison of dual issue on with off, the pair counters and the mutation check works without dual issue.
- **Fixed on master by #804: a bug that this work ran into, in which dual issue plays no part.** An FP result could be written after a younger FLW from the network to the same register, which then kept the older value: `fadd.s f5,f2,f2; flw f5,16(x3)` with the FLW from the DRAM, while forced responses of older FLWs held the FADD's result at the write port. Now a result at the port is always written, and a forced response that finds the port taken waits a cycle in FLW_WB. Level 2 had the same case (5.11); this branch is rebased onto the fix (11.6).

## 10. Corrections made along the way

- The fetch is a 4-word line with one word muxed out, not two instructions.
- An earlier estimate said the bump needs its own adder. It does not: with the same-pointer rule the idle ALU does it, and FSW is a free partner.
- Numbers for code "as compiled today" were dropped once rescheduling was taken as given. The scripts that produced them (`flw.py`, `flw2.py`, `oracle.py`) are kept only for reference.
- The raw pair bit must not pick the next PC on its own (5.9): with the trace interrupt enabled the FP instruction was skipped. Found by reading, before any RTL.
- An instruction right behind a CSR instruction must not be paired (5.9).
- "Unaligned loops cost roughly 2 points" and the other model numbers stand: the model's timing rules match the RTL (6.1).
- 5.7 asked whether a pair should be able to split, and the first answer was no: on the loops, with local data, it gains nothing. That is true and it missed the point. Issued as a unit, a pair can be slower than no pair, when the first instruction is a load. That was found while FLW;FP was being written, where it is the common case, and then in the base pairing (5.7, 5.10).
- FLW;FP was first written on pairs that leave ID as a unit, with a 6-bit counter that stopped pairing FLWs for 63 FLWs after one from the DRAM. It passed its tests, and it was the wrong fix: it hid one case of 5.7 and kept the cause. It was taken out when 5.10 came.
- The second write port first took the FPU's result only in a cycle in which a load was written. A stream with loads from DMEM and from the DRAM in turn was then slower at level 2 than at level 1 (794 cycles for 762), because a response that is not forced waited for the FPU to be idle. Now the FPU's result always has the second port (5.11).
- With 5.10 it was said that a pair is never slower than its two instructions one after the other. That holds for the wait in ID. A load response that waits for a cycle in which nothing else writes can still wait longer (5.10).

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

### 11.5 FLW;FP (level 2), 29 Nov 2026

On the Mac, with the tools of 11.1. "Level 1" is the base pairing, "level 2" adds FLW;FP. Nobody else has reviewed or run this, and it has not run in a four-state simulator.

- **Off and level 1 are what they were.** In the single-tile tests off prints what base prints in every run below. The 16x8 regression and the interrupt tests at level 0 and level 1: below. (The random programs have new snippets with FLWs, so their totals are not those of 11.4.)
- **`make test REF=fe04697c`**: 300 random programs per mode on base, off, level 1 and level 2, the 292 directed cases, and zeros against random initial values (20 programs, 3,120 runs): no finding. Cycles in `plain`: 28,198,525 on base and off, 28,093,181 at level 1, 28,046,758 at level 2.
- **10,000 random programs** (2,000 per mode): no difference between base, off, level 1 and level 2. Pairs: 3,443,938 at level 1 and 5,878,375 at level 2, 2,435,127 of them with an FLW. The first instruction left ID by itself 1,433,886 times at level 1 and 2,251,164 times at level 2 (an FLW 806,318 times), and an interrupt was taken between the two 23,382 and 38,614 times. At level 2 a load and a result of the FPU were written in the same cycle 1,274,818 times, 2,184 of them with a forced response, and to one register 3 times (5.11); an FDIV result waited for the FPU in 41,247 cycles.
- **Zeros against random initial values** on the 1,500 programs of `make test`: no difference in 175,500 runs on off, level 1 and level 2.
- **Directed cases**: 140 of the 292 have a stream of FLW pairs: the interrupt in each of 64 cycles, the cold icache, the trace interrupt, the freezes and the stress cases of 11.2, with the data in DMEM and in the DRAM; at level 2 nearly all their FLWs must have been the first of a pair. Three more fail if dual issue on takes more cycles than off: the cases of 11.4 with an FLW in front (`flw f8; flw f9; fadd.s f1,f1,f8; fadd.s f4,f4,f9`), and a stream of FLW pairs with loads from DMEM and from the DRAM in turn. One has an FDIV whose result is ready while the FPU has a result in every cycle: it must wait, and its flag must not be lost.
- **Mutation check**: 75 bugs, 18 of them in the logic of level 2. 74 are caught. Four only make something wait where it need not (the first instruction for the second, the second one for the load of the FLW in front, a load response for the FPU), and the directed cases catch those by their cycles. The one that is not caught is the one of 11.1.
- **icache alone**: lines of 2, 4, 8 and 16 words at levels 1 and 2; 17 of 17 bugs put into the icache and the pair rule are noticed.
- **`make regress`, 16x8 pod**: 143 tests at level 0, 1 and 2, with the same verdicts as base (142 pass; `pc_profiler` fails on base as well). Level 0 has the finish times of base in all 195 simulations. Level 1 against level 0: 8 earlier and none later, as before. Level 2 against level 1: 6.2.
- **Interrupt tests**: 33 of 33 at each level. Level 0 has the finish times of base, and levels 1 and 2 those of level 0 but for `remote_float_test`, which is one cycle earlier. `trace_dual_issue_test` has a second traced block with FLW pairs now and finishes at 706000 at every level.
- **Simulation-only modules and `dual_issue_asm_test`**: with dual issue off, `vanilla_stats.csv`, `vanilla_operation_trace.csv` and `vanilla.log` are byte-identical to base on five programs, and at levels 1 and 2 the profiler counts the instructions of level 0. `dual_issue_asm_test` has seven more cases for level 2 (an FLW pair at each place in a line, an FP instruction that reads or writes what the FLW loads, pairs back to back, both results read at once, FLWs from the DRAM, an FDIV and a remote load on their way to the FLW's register, a branch in front and a jump into the pair). On the 4x2 pod it finishes at 1,607,000 on base and off, 1,579,000 at level 1 and 1,567,000 at level 2, where the tracer shows 11 cycles with two FP writes.
- **Is a higher level ever slower?** Random programs under the four timing conditions without a random element, so that a difference in cycles is the core's. With FP code (3,000 programs, 12,000 runs): level 1 is never slower than off and level 2 never slower than level 1. With integer code (2,000 programs, 8,000 runs), where a pair exists only where a jump lands behind an integer instruction: level 1 is slower than off in 35 runs (20 programs), by one or two cycles, and faster in 2,702. Those are load responses that wait for an empty WB (5.10).
- The model against the RTL, and the measurements with DRAM data: 6.2.

Not covered, beyond the list in 11.3: a second review, VCS (`xcheck.sv` watches the second write port, but has not run), the hardened regfile (level 2 does not build with it), synthesis.

### 11.6 Rebased onto the FP write-order fix (#804), 5 Dec 2026

The four commits of level 2 were replayed onto #803 after its rebase onto master `795245e9`, which has the fix of section 9 (#804). There was one conflict, in the FP write-back, and it was resolved on #804's code (5.11). Run on Linux: the single tile in Verilator 5.055 (clang 23) and in VCS Y-2026.03-SP2 (four-state, with `xcheck.sv`); the 4x2 pod in VCS.

- **Off and level 1 are what they are on master and on #803.** In the directed cases and 5,000 random programs (1,000 per mode), off prints what master (`795245e9`) prints, and level 1 what #803 (`3fabafe9`) prints at level 1: every trace line, with its cycle. Against off, levels 1 and 2 must leave the same final state, send the same requests and give every register the same sequence of values (consecutive equal values count once, so this checks values, not every write).
- **Level 2**, before the FDIV change below, printed in the same runs what the branch before the rebase prints with the port of the fix that review package 136 carried (`repro/waw/fix-on-flw-head.patch`) and #804's two integer-side commits. Without those two commits 403 of the 4,000 programs with FP code differ in timing.
- No finding in those runs at any level. Zeros against random initial values (20 programs, 2,340 runs): no difference. Two writes to one FP register in one cycle (counter 34): none.
- **VCS, four-state**: the 317 directed cases and 1,000 random programs (200 per mode): no finding, and the same cycles as Verilator.
- **A new directed case**, `forced-flwbusy` at 24 response latencies: forced responses come back while FLWs from DMEM keep the first write port busy, so an FLW in MEM has to wait while a forced response goes into FLW_WB. The mutation check did not catch the mutant that lets that FLW go on (`w2_stall`); 19 of the 24 catch it now.
- **Mutation check**: 76 of 77 caught. The one that is not is `pair_branch`, as before (11.1). `w2_never` and `w2_stall` were moved to the new write-back; `w2_fdiv` drops the OR of the flags, `w2_fdiv_wait` makes FDIV wait for any FPU result again, and `w2_fdiv_same` lets it be written beside an FPU result for its own register. Four of the 76 only cost cycles and are caught by the cycle checks of the directed cases (`w2_resp_wait`, which looked like one, is caught by the assertion on two writes to one register, and is not only slower: a forced response finds the port taken); `w2_fdiv_same` is caught because a value that nobody reads goes missing from the sequence of values of a register, not by a wrong final value.
- **FDIV beside an FPU result** (5.11), added after the rebase: on the random programs with response timing that has no random element (11,000 runs), level 2 takes fewer cycles than without it in 1,232 runs and one more in 6. In those six the FDIV, written a cycle earlier, lets an FLW that waited for it take the first port in the cycle in which a load response would have been written. Across the random programs an FDIV result waited in 6,453 cycles before and in 1,639 now; what is left is a wait for the first port or for an FPU result to the same register. Without that last condition a register can be written with another sequence of values than with single issue (the FPU's value, which nobody can read, is not written at all), and `run.py` found that in about 6 % of the FP programs. The loops of 6.2 have no FDIV. The directed case `fdiv-flags` (an FMUL that overflows and an FDIV by zero, back to back) requires at level 2 that the two results are written in one cycle with their different flags (counter 38), and `fflags` must then read 0x0d, and 0 once cleared.
- **Added after review**: an assertion that two writes to one FP register in a cycle have a load response on the first port, which never fired in the runs above (rerun with it), and a unit test of the two-port register file (`testbenches/regfile`: all 4,096 combinations of the two write enables and addresses, with x0 tied to zero and not, read back on three ports), which passes in Verilator and VCS and fails when the second port is made to win. 317 directed cases in all.
- **Write order on one tile** (`repro/waw/net` of review package 136: 8 kinds of program, 18,432 runs each): no wrong value at level 0, 1 or 2. The branch before the rebase: 114 (`flwbusy`) and 104 (`pairs`) at level 2, as reported then; master none.
- **`flw_write_order_asm_test`** has two more cases, for level 2: in case 3 FLWs from DMEM keep the responses' port busy, in case 4 FLW;FP pairs do, and the older result is the FP instruction of one. On the 4x2 pod it passes at levels 0, 1 and 2 (finish 23,184,000, 23,137,000 and 21,835,000). The branch before the rebase fails it at level 2 in case 3, and in case 4 when case 3 is left out.
- **4x2 pod, VCS**: `dual_issue_asm_test` finishes at 1,607,000 off, 1,578,000 at level 1 (1,579,000 before #804) and 1,567,000 at level 2. The 33 interrupt tests pass at each level. Levels 1 and 2 finish when off does but for `remote_float_test`, one cycle earlier, and level 1 when #803 does in the 32 tests whose program is the same (`trace_dual_issue_test` has the second traced block here: 706,000 at every level).
- **icache alone**: passes in Verilator and in VCS.
- **Loops and streams (6.2)**: with local data no change at any level. With the data in the DRAM level 2 is the same in all 212 cases; off and level 1 change as #804 changed them. The streams take the same cycles.

Not run here: the 16x8 `make regress` and synthesis (both in 11.8). Not run at all: the hardened regfile.

### 11.7 After a second review, 5 Dec 2026

A second review (the code-review tool) found no bug in the core's RTL, and fifteen things around it, all done since:

- **Profiler.** The bubble classifier did not see an FLW pair wait for the FLW's own destination and left those cycles unknown; it now charges them to what that register waits for. Its scoreboard tracker recorded a load that left ID ahead of its partner too late; that was #803's, and is fixed there (11.4). The review's directed programs are now classified alike at levels 0, 1 and 2, and over 200 random programs the unknown bubbles are 1,111, 1,116 and 1,137 (the review found five times as many at level 2). `simv-profile` and `simv-pc-histogram` build and run at level 2.
- **Trace.** The FP column shows the FPU's write first and a write of the first port in the same cycle after it; `trace_parser.py` reads both.
- **Hardened regfile at level 2** (5.11): port 0 is connected by name, and an elaboration-time `$fatal` stops VCS, leaves the regfile unelaborated in Design Compiler (so the design does not link), and stops Verilator unless it runs with `-Wno-fatal`, where the check at the start of simulation does.
- **RTL tidying, with no change in behaviour.** The FPU's write port is three continuous assignments with one localparam for "the FPU has a port of its own"; the scoreboard's fourth source port is used by index and tied to 0 below level 2; the OR of the flags is masked by its valid; the new assertions are under `BSG_HIDE_FROM_SYNTHESIS`; the FDIV comment says that waiting for an FPU result to its own register keeps the order of values, not the final value. Off prints what master prints, level 1 what #803 prints and level 2 what it printed before, every trace line with its cycle, in all directed cases and in 4,000 random programs with FP code.
- **Tests.** `forced-flwbusy` at latencies 1 to 19, and each run must force responses and hold an FLW in MEM (above 19 nothing was forced or held). `flw-together`: 64 FLW pairs, at least 60 must leave ID together. `run.py` requires FLW pairs issued together at level 2, and `cases.py` asks for pairs only from the levels at which the chosen cases pair. Test 4 of `flw_write_order_asm_test` aligns its pairs (`.balign 8`); the branch before the rebase still fails it at level 2 in case 3, and in case 4 when case 3 is left out. The regfile test has a `.gitignore` and the icache test's error check. 313 directed cases.
- **Random programs.** The FLW snippets come beside the other snippets instead of in place of some, so the integer;FP pairs are as frequent as without them (level 1, 200 programs of `plain`: 169,498 pairs issued, 165,619 with the generator of #803). A few rare level-1 events stay less frequent (a forced integer response with a pair in EXE: 42 against 179). `fp_free`, `fp_reads` and `s_flw_near` use `fp_side` and `fp_use`, so FMIN and FMAX are now the FP half of FLW pairs (836 times in 300 programs). The longer programs showed one thing the comparison of requests did not allow for: with remote interrupts at fixed cycles the handler runs at another place when the core is faster, and the icache refills its lines in another order (3 of 1,000 programs of `irq`); in those variants the instruction fetches are now left out of the comparison, and loads and stores must still agree.
- **Mutation check**: 82 mutants, 81 caught; the one that is not is `pair_branch`, as before (11.1). `flw_never` and `flw_split` (FLW pairs never formed, or never leaving ID together) are caught by the new coverage checks; `p1_resp_fpu`, `p1_fpu1_wait` and `p1_fpu_port` break the port that the FPU shares with the loads (#804) and are built at level 1. Six only cost cycles: `first_never`, `first_mask`, `first_flw_own`, `w2_fdiv_wait`, `flw_never` and `flw_split`.
- **Results**: the 313 directed cases and 5,000 random programs (1,000 per mode) at levels 0, 1 and 2: no finding; zeros against random initial values: no difference; VCS, four-state: the 313 directed cases and 1,000 random programs (200 per mode), no finding, with the cycles of Verilator. 4x2 pod, VCS: `flw_write_order_asm_test` passes at levels 0, 1 and 2 (23,256,000, 23,209,000 and 21,905,000 with the aligned pairs), `dual_issue_asm_test` finishes at 1,607,000, 1,578,000 and 1,567,000, and the 33 interrupt tests pass at each level with the finish times they had. The icache and regfile unit tests pass in Verilator and VCS.

The 16x8 `make regress` and synthesis followed: 11.8.

### 11.8 Synthesis and the 16x8 regression, 5 Dec 2026

On the branch as in 11.7 and on master `795245e9`, which has #804.

- **Synthesis**: Design Compiler, the core alone (`vanilla_core` with the parameters of the 16x8 pod; the icache and the DMEM are memory macros, the FP regfile is `regfile_synth`), one run per build at 825 ps. Slack in ps; area and leakage against master:

| | master | off | level 1 | level 2 |
|---|---|---|---|---|
| worst slack, register to register | -12.6 | -10.0 | -24.8 | -23.0 |
| endpoints that miss, and their total slack | 26, -109.5 | 13, -80.0 | 17, -196.3 | 52, -330.9 |
| standard-cell area | | -0.2% | +0.8% | +9.6% |
| area with the two memory macros | | -0.1% | +0.4% | +4.2% |
| FP regfile area | | -2.3% | -3.3% | +31.9% |
| leakage | | -6.0% | -5.8% | +12.0% |

- **The worst path** is the icache fetch loop in every build: from the icache macro back to its own address. Level 1 puts the pair mark on it; level 2 adds nothing to it. In this flow two builds of the same logic differ by up to about 10 ps, so off is as fast as master, and level 2 as level 1.
- **The paths that level 2 adds**: the FPU's result forwarded to the FP instruction in ID misses FP_EXE's operand register by 2.0 ps (it meets by 1.1 at level 1 and by 0.0 on master). The second write port's enables and addresses meet by 90 ps; the regfile's write data meets by 0.1 ps, as at level 1 (0.5 on master).
- **The other endpoints that miss at level 2** are mostly in the FPU: 28 registers that Design Compiler retimed into the multiply-add miss by up to 11.6 ps (0.3 at level 1). Those paths run inside the FPU from one retimed register to the next, which level 2 does not change; the FPU has 37 fewer retimed registers than at level 1.
- **Area**: of what level 2 adds to level 1, four fifths is the FP regfile with its second write port; the rest is the pair rule in the icache, the forwarding, the write-back and the scoreboard's fourth source port. Two thirds of the added leakage is in the regfile too, though in this flow leakage has differed by 10% between builds of the same logic.
- **`make regress` on the 16x8 pod, VCS**: master has 143 tests with 196 simulations, the branch 144 with 197 (`dual_issue_asm_test` is new), run at levels 0, 1 and 2. All pass, on master and at each level. Off finishes when master does in 195 of the 196; the other is `flw_write_order_asm_test`, which has two more cases here (25,069,000 against 12,442,000). Level 1 against off: 188 the same, 9 earlier and none later, `fmul_asm_test` by 3.3%, `dual_issue_asm_test` by 1.7%, `kmean` by 0.93%, `flw_write_order_asm_test` by 0.20% and five others by less than 0.1%. Level 2 against level 1: 6.2.

### 11.9 FSW;FP (level 3), 6 Dec 2026

Run on Linux with the tools of 11.6. "Level 3" adds FSW;FP to level 2 (5.12).

- **Off and levels 1 and 2 are what they were.** In the 362 directed cases and 1,000 random programs (200 per mode), each prints what the level-2 branch (`f8ec43b4`) prints at the same level, every trace line with its cycle.
- **5,000 random programs** (1,000 per mode) at off and levels 1 to 3: no finding. In `plain`, 472,847 FSW pairs were issued at level 3, and in 102,305 of them the FSW left ID first; an FSW in front waited for an FP result on its way to the regfile in 420,803 cycles, on the FP scoreboard in 673,129 and for an FLW from DMEM in EXE in 16,355, and in 136,875 pairs the FP instruction wrote what its FSW stores. Zeros against random initial values (20 programs, 3,120 runs): no difference.
- **Directed cases**: 49 more, 362 in all (`cases.py`). 44 run streams of FSW pairs, with the stores to DMEM or to the DRAM, under the interrupt in each of 16 cycles, a cold icache, the trace interrupt, freezes and the stress cases, and load two of the stored values back. `fsw-flw-dmem` and `fsw-flw-dram` put an FSW pair right behind an FLW of what it stores and require the FSW to wait for it (counters 42 and 43); `first-fsw-dmem` and `first-fsw-dram` require the FSW to go ahead of its waiting FP instruction and dual issue not to take more cycles than off; in `fsw-together`, 60 or more of 64 FSW pairs must leave ID together.
- **VCS, four-state** (with `xcheck.sv`): the 362 directed cases and 1,000 random programs (200 per mode) at off and levels 1 to 3, no finding; level 3 prints what it prints in Verilator, every trace line with its cycle (the directed cases and 200 programs of `plain`).
- **Mutation check**: 93 mutants, 92 caught; the one that is not is `pair_branch`, as before (11.1). The eleven new ones break the pair rule (FMAs allowed: an assertion fires; FSW pairs never formed or never together: the coverage checks), the third read port (its address, its read enable, the mux in front of the conversion), the two waits that moved to the integer side (the register or the valid of the scoreboard's fourth port, the FLW in EXE), the wait for a register cleared in this cycle, and the FSW's own scoreboard dependency.
- **icache alone**: lines of 2 to 16 words at levels 1 to 3, with an FSW in front of a two-operand FP instruction (a pair at level 3) and in front of an FMA (never a pair): passes in Verilator and VCS.
- **4x2 pod, VCS**: `dual_issue_asm_test` has six more cases (17 to 22) and finishes at 2,116,000, 2,086,000, 2,075,000 and 2,066,000 at levels 0 to 3. `flw_write_order_asm_test` passes at each level (level 3 as level 2: 21,905,000). The 33 interrupt tests pass at each level with the finish times of level 2. `simv-profile` and `simv-pc-histogram` build and run at level 3.
- **Profiler**: over 200 random programs, the bubbles that the classifier leaves unknown are 1,218, 1,226, 1,246 and 1,244 at levels 0 to 3; at level 3 with the classifier before this change, 2,357.
- **Loops and streams**: 6.3.
- **`make regress`, 16x8 pod, VCS**, at level 3: 144 tests and 197 simulations, all pass. Against level 2 (11.8), 196 finish at the same time, and `dual_issue_asm_test`, which has six more cases here, later (2,200,000 against 1,671,000).
- **Synthesis** (as in 11.8, at 825 ps): level 3 adds 65 um^2 of standard cells to level 2 (0.8%), and its worst path is the icache fetch loop, at -27.6 ps against -23.0 at level 2. A variant that chooses the third port's address and read enable for every FSW, without the pair mark, gave -29.2 ps and 0.3% less standard-cell area than level 2: the few ps are the noise of the flow. Level 2 of this tree gives the figures of 11.8 exactly.

### 11.10 Pointer bumps (level 4), 6 Dec 2026

Run on Linux with the tools of 11.6. "Level 4" adds the pointer bump to level 3 (5.13).

- **Off and levels 1 to 3 are what they were.** In the 427 directed cases and 1,000 random programs (200 per mode), each prints what the level-3 branch (`5fe77ede`) prints at the same level, every trace line with its cycle.
- **5,000 random programs** (1,000 per mode) at off and levels 1 to 4: no finding. In `plain`, 774,707 bumps were issued at level 4: 305,966 with an FLW from DMEM, 256,530 with a load or store to the network and 212,211 with an FSW to DMEM. The ADDI's result was forwarded from EXE 241,648 times. A bump waited on the integer scoreboard (for its base register or the ADDI's destination) in 469,502 cycles and on the FP scoreboard's fourth port (its FLW's destination, or what its FSW stores) in 1,108,293; a forced integer response met an FLW bump in MEM 156 times. Zeros against random initial values (20 programs, 3,900 runs): no difference.
- **Directed cases**: 65 more, 427 in all (`cases.py`). 61 run streams of bumps (`flw f; addi x26, x26, 4; fadd.s`): from DMEM, from the DRAM, and FSWs to DMEM that store the sum, under the interrupt in each of 16 cycles, a cold icache, the trace interrupt, freezes and the stress cases. `first-bump-dmem` and `first-bump-dram` run 64 bumps back to back, each FLW off the pointer that the ADDI before it bumped: no more cycles than off, and from DMEM 48 or more fewer (212 against 276). `bump-waw-int` and `bump-waw-fp` make a bump wait for its ADDI's register (a load from the DRAM on its way) or its FLW's (an FDIV or a load from the DRAM), and check that the bump's values stay.
- **VCS, four-state** (with `xcheck.sv`): the 427 directed cases and 1,000 random programs (200 per mode) at off and levels 1 to 4, no finding, with the cycles of Verilator; level 4 prints what it prints in Verilator, every trace line with its cycle (the directed cases and 200 programs of `plain`).
- **Mutation check**: 111 mutants, 110 caught; the one that is not is `pair_branch`, as before (11.1). The eighteen new ones break the pair rule (an ADDI on another register: the ALU then adds to the wrong one), what EXE gets (the FLW as its instruction, no write for the ADDI), the load's destination in the LSU, the FP scoreboard and FLW_WB, the ADDI's result in MEM (with a remote and with a DMEM load or store), the two places that leave a bump out of the integer loads, the integer scoreboard's check of the ADDI's destination, the FP checks against EXE and MEM, the FSW's checks against an FLW bump in EXE and MEM, and the fourth scoreboard port for a bump's FLW. `bump_never` is caught by the coverage check, and `bump_stall`, which only costs cycles, by `first-bump-dmem`.
- **icache alone**: lines of 2 to 16 words at levels 1 to 4, with an FLW or FSW followed by an ADDI on its base register (a bump at level 4) and an FLW followed by an ADDI on another register (never a pair): passes in Verilator and VCS.
- **4x2 pod, VCS**: `dual_issue_asm_test` has seven more cases (23 to 29: a bump at each place in a line, FSW bumps back to back, an ADDI that writes another register or x0 that is read right after, bumps with the FLW from and the FSW to the DRAM, a bump that waits for its ADDI's register and one that waits for its FLW's, a branch in front and a jump to the ADDI, and two that are not bumps) and finishes at 2,663,000, 2,632,000, 2,621,000, 2,612,000 and 2,602,000 at levels 0 to 4. `flw_write_order_asm_test` and the 33 interrupt tests pass at each level, at level 4 with the finish times of level 3. `simv-profile` and `simv-pc-histogram` build and run at level 4.
- **Profiler**: over 200 random programs, the bubbles that the classifier leaves unknown are 1,153, 1,168 and 1,199 at off, level 3 and level 4; at level 4 with the classifier before this change, 2,627.
- **Loops**: 6.4.
- **`make regress`, 16x8 pod, VCS**, at level 4: 144 tests and 197 simulations, all pass. Against level 3 (11.9), 190 finish at the same time, 6 earlier (6.4) and `dual_issue_asm_test`, which has seven more cases here, later (2,760,000 against 2,200,000).
- **Synthesis** (as in 11.8, at 825 ps; levels 3 and 4 of this tree): level 4 adds 131 um^2 of standard cells to level 3 (1.6%) and 34 flops (20 in ID, EXE and MEM, the rest where Design Compiler retimed the FPU), and its worst path is the icache fetch loop, at -28.1 ps against -24.1 at level 3. Level 3 of this tree, the same logic as in 11.9, gives -24.1 ps and 1.5% less standard-cell area than it did there: the differences are the noise of the flow.

## 12. Where things are

In the repository (branch `dual-issue`):
- RTL: `v/vanilla_bean/{dual_issue_pair,icache,vanilla_core,bsg_vanilla_pkg}.sv`, `bsg_vanilla_defines.svh`; for level 2 also `regfile.sv`, `regfile_synth.sv` and `scoreboard.sv`.
- Simulation: `testbenches/common/v/vanilla_core_{profiler,trace,pc_histogram}.sv`, `vanilla_exe_bubble_classifier.sv`.
- Tests on a pod: `software/spmd/dual_issue_asm_test` (cases 10 to 16 for level 2, 17 to 22 for level 3, 23 to 29 for level 4), `software/spmd/interrupt_tests/trace_dual_issue_test.S`, and cases 3 and 4 of `software/spmd/flw_write_order_asm_test` for level 2.
- Single-tile testbench: `testbenches/single_tile` (see its `README.md`): the testbench, the program generator, the random, directed and initial-value checks, the comparison of dual issue on with off, the pair counters and the mutation check.
- icache unit test: `testbenches/icache`. The FP regfile's two write ports alone: `testbenches/regfile`.
- Build a machine with dual issue on: `make VERILATOR="verilator +define+BSG_VANILLA_DUAL_ISSUE=1" ...` in `machines/` (`VCS="vcs +define+..."` for VCS); `=2` for FLW;FP as well, `=3` for FSW;FP too, `=4` for pointer bumps.

Kept outside the repository, with review package 00000134 and the ones after it:
- `perf/`: `loops.py` (model versus RTL, on the single-tile testbench), `loops_dram.py` (the same loops with their data in the DRAM), `model_corpus.py`, `split_study.py`, `corpus/` (kernels built with the group's GCC 9.2).
- `pod/`: scripts that build the 4x2 pod three ways and run 16 prebuilt program images.
- `synth/`: a synthesis request for one core, three ways (before the change, dual issue off, on), with all source files in it.
- The reviewer's report and its evidence.

The profiler scripts behind 8.1 (`prof.sh`, `stats_split.py`) and the scripts that ran the regressions three ways are not kept anywhere but on the machine that ran them.
