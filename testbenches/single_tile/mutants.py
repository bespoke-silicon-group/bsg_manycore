#!/usr/bin/env python3
"""Mutation check of the dual-issue tests.

Each mutant breaks one piece of the dual-issue logic in a copy of this tree's v/ directory.
run.py must then report findings when it compares
the mutant (in the role of dual issue on) with this tree's simulator with dual issue off, or
else cases.py must. A few only cost cycles, and the checks of cycles and counters in the
cases catch those: first_never, first_mask and first_flw_own make an instruction of a pair
wait where it need not, w2_fdiv_wait does so to an FDIV result, flw_split sends every FLW
ahead of its FP instruction, and flw_never never pairs an FLW; fsw_split and fsw_never do
the same to FSWs. Each mutant is built at level 2, except the p1_ ones, which break the FP
write port that the FPU shares with the loads below level 2 and are built at level 1, and
the fsw_ ones (FSW pairs), built at level 3, and the bump_ ones (pointer bumps), built at
level 4; bump_stall only costs cycles. A mutant that is
not caught is a hole in the tests, or cannot change behaviour: pair_branch is the one of that
kind (a branch as the first instruction of a pair is masked again when a line is written and
when it is read).

usage: mutants.py [name ...]      (make mutants)
One line per mutant. The exit status is 0 if all but pair_branch are caught.
"""
import os, shutil, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__))
BUILD = os.environ.get('BUILD', os.path.join(HERE, 'build'))
V = os.path.join(HERE, '..', '..', 'v')
VC = 'vanilla_bean/vanilla_core.sv'; IC = 'vanilla_bean/icache.sv'; DP = 'vanilla_bean/dual_issue_pair.sv'
M = {
 'csr_in_id':   (VC, "assign dual_en = ~mie_r.trace & ~id_r.decode.is_csr_op;", "assign dual_en = ~mie_r.trace;"),
 'no_trace':    (VC, "assign dual_en = ~mie_r.trace & ~id_r.decode.is_csr_op;", "assign dual_en = 1'b1;"),
 'npc':         (VC, "npc_n = exe_r.pc_plus4[2+:pc_width_lp] + exe_r.dual;", "npc_n = exe_r.pc_plus4[2+:pc_width_lp];"),
 'skip':        (IC, "pc_r[0+:icache_block_offset_width_lp] + 1'b1 + dual_o;", "pc_r[0+:icache_block_offset_width_lp] + 1'b1;"),
 'bypass':      (VC, "assign stall_bypass_fp = id_fp.decode.is_fp_op & stall_bypass_fp_frs;", "assign stall_bypass_fp = id_r.decode.is_fp_op & stall_bypass_fp_frs;"),
 'local_load':  (VC, "((id_fp.decode.read_frs1 & id_frs1_equal_exe_rd & exe_r.decode.write_frd)", "((id_r.decode.read_frs1 & id_frs1_equal_exe_rd & exe_r.decode.write_frd)"),
 'local_load2': (VC, "|(id_fp.decode.read_frs2 & id_frs2_equal_exe_rd & exe_r.decode.write_frd)", "|(id_fp.decode.read_frs2 & id_rs2_equal_exe_rd & exe_r.decode.write_frd)"),
 'sb_src':      (VC, "id_r.instruction.rd), id_fp.instruction[31:27], id_fp.instruction.rs2, id_fp.instruction.rs1};", "id_r.instruction.rd), id_r.instruction[31:27], id_r.instruction.rs2, id_r.instruction.rs1};"),
 'sb_dest':     (VC, ",.dest_id_i(id_fp.instruction.rd)", ",.dest_id_i(id_r.instruction.rd)"),
 'sb_reads':    (VC, "{id_r.dual & (id_r.decode.write_frd | id_fsw_first) & ~id_first_done_r, id_fp.decode.read_frs3, id_fp.decode.read_frs2, id_fp.decode.read_frs1};", "{id_r.dual & (id_r.decode.write_frd | id_fsw_first), id_r.decode.read_frs3, id_r.decode.read_frs2, id_r.decode.read_frs1};"),
 'sb_writes':   (VC, ",.op_writes_rf_i(id_fp.decode.write_frd)", ",.op_writes_rf_i(id_r.decode.write_frd)"),
 'fwd1':        (VC, "assign frs1_forward_v = id_fp.decode.read_frs1 & (id_frs1 == float_rf_waddr) & float_rf_wen;", "assign frs1_forward_v = id_fp.decode.read_frs1 & (id_rs1 == float_rf_waddr) & float_rf_wen;"),
 'fwd3':        (VC, "assign frs3_forward_v = id_fp.decode.read_frs3 & (id_frs3 == float_rf_waddr) & float_rf_wen;", "assign frs3_forward_v = id_r.decode.read_frs3 & (id_frs3 == float_rf_waddr) & float_rf_wen;"),
 'sel_rs1':     (VC, "assign select_rs1_to_fp_exe = id_fp.decode.read_rs1;", "assign select_rs1_to_fp_exe = id_r.decode.read_rs1;"),
 'fp_nop':      (VC, "if (flush | stall_id | ~id_fp.decode.is_fp_op) begin", "if (flush | stall_id | ~id_r.decode.is_fp_op) begin"),
 'rm':          (VC, "assign fpu_rm = frm_e'((id_fp.instruction.funct3 == eDYN)\n    ? frm_r\n    : id_fp.instruction.funct3);", "assign fpu_rm = frm_e'((id_r.instruction.funct3 == eDYN)\n    ? frm_r\n    : id_r.instruction.funct3);"),
 'fp_rd':       (VC, "rd: id_fp.instruction.rd,", "rd: id_r.instruction.rd,"),
 'bypass_exe':  (VC, "(id_fp.decode.read_frs2 & id_frs2_equal_fp_exe_rd & fp_exe_ctrl_r.fp_decode.is_fpu_float_op)", "(id_fp.decode.read_frs2 & id_rs2_equal_fp_exe_rd & fp_exe_ctrl_r.fp_decode.is_fpu_float_op)"),
 'bypass_fpu1': (VC, "|(id_fp.decode.read_frs1 & (id_frs1 == fpu1_rd_r) & fpu1_v_r)", "|(id_fp.decode.read_frs1 & (id_rs1 == fpu1_rd_r) & fpu1_v_r)"),
 'bypass_mem':  (VC, "|(id_fp.decode.read_frs3 & id_frs3_equal_mem_rd & mem_ctrl_r.write_frd);", "|(id_r.decode.read_frs3 & id_frs3_equal_mem_rd & mem_ctrl_r.write_frd);"),
 'bypass_mem1': (VC, "|(id_fp.decode.read_frs1 & id_frs1_equal_mem_rd & mem_ctrl_r.write_frd)", "|(id_fp.decode.read_frs1 & id_rs1_equal_mem_rd & mem_ctrl_r.write_frd)"),
 'bypass_mem3': (VC, "|(id_fp.decode.read_frs3 & id_frs3_equal_mem_rd & mem_ctrl_r.write_frd);", "|(1'b0 & id_frs3_equal_mem_rd & mem_ctrl_r.write_frd);"),
 'bypass_exe3': (VC, "|(id_fp.decode.read_frs3 & id_frs3_equal_fp_exe_rd & fp_exe_ctrl_r.fp_decode.is_fpu_float_op)", "|(id_r.decode.read_frs3 & id_frs3_equal_fp_exe_rd & fp_exe_ctrl_r.fp_decode.is_fpu_float_op)"),
 'bypass_fpu13':(VC, "|(id_fp.decode.read_frs3 & (id_frs3 == fpu1_rd_r) & fpu1_v_r)", "|(id_r.decode.read_frs3 & (id_frs3 == fpu1_rd_r) & fpu1_v_r)"),
 'local_load3': (VC, "|(id_fp.decode.read_frs3 & id_frs3_equal_exe_rd & exe_r.decode.write_frd));", "|(id_r.decode.read_frs3 & id_frs3_equal_exe_rd & exe_r.decode.write_frd));"),
 'fwd2':        (VC, "assign frs2_forward_v = id_fp.decode.read_frs2 & (id_frs2 == float_rf_waddr) & float_rf_wen;", "assign frs2_forward_v = id_fp.decode.read_frs2 & (id_rs2 == float_rf_waddr) & float_rf_wen;"),
 'rf_addr':     (VC, ",.r_addr_i({(if_fsw_first ? instruction.rs2 : if_fp.instruction[31:27]), if_fp.instruction.rs2, if_fp.instruction.rs1})", ",.r_addr_i({(if_fsw_first ? instruction.rs2 : instruction[31:27]), instruction.rs2, instruction.rs1})"),
 'rf_read':     (VC, "assign float_rf_read[0] = id_n.fp.decode.read_frs1 & rf_read_en;", "assign float_rf_read[0] = id_n.decode.read_frs1 & rf_read_en;"),
 'pc8':         (VC, "pc_n = dual ? pc_plus8 : pc_plus4;", "pc_n = pc_plus4;"),
 'id_dual':     (VC, "      dual: dual,\n      fp: if_fp,", "      dual: 1'b0,\n      fp: if_fp,"),
 'exe_dual':    (VC, "      dual: id_r.dual & ~id_first_only,\n      bump: id_bump,", "      dual: 1'b0,\n      bump: id_bump,"),
 'fp_decode':   (VC, "      fp_decode: if_fp_decode,", "      fp_decode: fp_decode,"),
 'branch_mask': (IC, "assign dual_o = dual_en_i & lower_sign_out & ~is_branch_instr & ~is_jal_instr;", "assign dual_o = dual_en_i & lower_sign_out & ~is_jal_instr;"),
 'jal_mask':    (IC, "assign dual_o = dual_en_i & lower_sign_out & ~is_branch_instr & ~is_jal_instr;", "assign dual_o = dual_en_i & lower_sign_out & ~is_branch_instr;"),
 'en_mask':     (IC, "assign dual_o = dual_en_i & lower_sign_out & ~is_branch_instr & ~is_jal_instr;", "assign dual_o = lower_sign_out & ~is_branch_instr & ~is_jal_instr;"),
 'next_word':   (IC, "icache_data_lo.instr[pc_r[0+:icache_block_offset_width_lp] + 1'b1].instr31to2", "icache_data_lo.instr[pc_r[0+:icache_block_offset_width_lp]].instr31to2"),
 'sign_keep':   (IC, ",lower_sign: needs_sign ? w_line[i].lower_sign : dual", ",lower_sign: dual"),
 'sign_junk':   (IC, ",lower_sign: needs_sign ? w_line[i].lower_sign : dual", ",lower_sign: w_line[i].lower_sign | dual"),
 'last_word':   (IC, "assign dual = 1'b0; // the next instruction is in another line", "assign dual = (instr.op == `RV32_OP_IMM); // the next instruction is in another line"),
 'pair_mul':    (DP, "int_side = (instr_i.funct7 != 7'b0000001); // not MUL, DIV or REM", "int_side = 1'b1;"),
 'pair_flw':    (DP, "`RV32_LUI_OP, `RV32_AUIPC_OP, `RV32_OP_IMM, `RV32_LOAD, `RV32_STORE: begin", "`RV32_LUI_OP, `RV32_AUIPC_OP, `RV32_OP_IMM, `RV32_LOAD, `RV32_STORE, `RV32_LOAD_FP: begin"),
 'pair_fsw':    (DP, "`RV32_LUI_OP, `RV32_AUIPC_OP, `RV32_OP_IMM, `RV32_LOAD, `RV32_STORE: begin", "`RV32_LUI_OP, `RV32_AUIPC_OP, `RV32_OP_IMM, `RV32_LOAD, `RV32_STORE, `RV32_STORE_FP: begin"),
 'pair_branch': (DP, "`RV32_LUI_OP, `RV32_AUIPC_OP, `RV32_OP_IMM, `RV32_LOAD, `RV32_STORE: begin", "`RV32_LUI_OP, `RV32_AUIPC_OP, `RV32_OP_IMM, `RV32_LOAD, `RV32_STORE, `RV32_BRANCH: begin"),
 'pair_jalr':   (DP, "`RV32_LUI_OP, `RV32_AUIPC_OP, `RV32_OP_IMM, `RV32_LOAD, `RV32_STORE: begin", "`RV32_LUI_OP, `RV32_AUIPC_OP, `RV32_OP_IMM, `RV32_LOAD, `RV32_STORE, `RV32_JALR_OP: begin"),
 'pair_csr':    (DP, "`RV32_LUI_OP, `RV32_AUIPC_OP, `RV32_OP_IMM, `RV32_LOAD, `RV32_STORE: begin", "`RV32_LUI_OP, `RV32_AUIPC_OP, `RV32_OP_IMM, `RV32_LOAD, `RV32_STORE, `RV32_SYSTEM: begin"),
 'pair_fcvt':   (DP, "`RV32_FMADD_S, `RV32_FMSUB_S, `RV32_FNMSUB_S, `RV32_FNMADD_S: begin", "`RV32_FMADD_S, `RV32_FMSUB_S, `RV32_FNMSUB_S, `RV32_FNMADD_S, `RV32_FCVT_S_W, `RV32_FMV_W_X: begin"),
 'pair_fdiv':   (DP, "`RV32_FMADD_S, `RV32_FMSUB_S, `RV32_FNMSUB_S, `RV32_FNMADD_S: begin", "`RV32_FMADD_S, `RV32_FMSUB_S, `RV32_FNMSUB_S, `RV32_FNMADD_S, `RV32_FDIV_S, `RV32_FSQRT_S: begin"),
 'pair_fcmp':   (DP, "`RV32_FMADD_S, `RV32_FMSUB_S, `RV32_FNMSUB_S, `RV32_FNMADD_S: begin", "`RV32_FMADD_S, `RV32_FMSUB_S, `RV32_FNMSUB_S, `RV32_FNMADD_S, `RV32_FEQ_S, `RV32_FLT_S, `RV32_FLE_S, `RV32_FMV_X_W: begin"),
 # with an FLW in front (dual issue level 2)
 'w2_never':    (VC, "assign float_rf_w2en = fpu_own_port_lp & fpu_float_v_lo;", "assign float_rf_w2en = 1'b0;"),
 'w2_fdiv':     (VC, "fcsr_fflags_li[1] = (fcsr_fflags_v_li[1] ? fcsr_fflags_li[1] : '0) | fpu_float_fflags_lo;", "fcsr_fflags_li[1] = fpu_float_fflags_lo;"),
 'w2_fdiv_wait': (VC, "    else if (fdiv_fsqrt_v_lo & ~(float_rf_w2en & (float_rf_w2addr == fdiv_fsqrt_rd_lo))) begin", "    else if (fdiv_fsqrt_v_lo & ~float_rf_w2en) begin"),
 'w2_fdiv_same': (VC, "    else if (fdiv_fsqrt_v_lo & ~(float_rf_w2en & (float_rf_w2addr == fdiv_fsqrt_rd_lo))) begin", "    else if (fdiv_fsqrt_v_lo) begin"),
 'w2_fflags':   (VC, "| fpu_float_fflags_lo;\n      fcsr_fflags_v_li[1] = 1'b1;", "| fpu_float_fflags_lo;"),
 'w2_fwd1':     (VC, "assign frs_forward_w2_v[0] = id_fp.decode.read_frs1 & (id_frs1 == float_rf_w2addr) & float_rf_w2en;", "assign frs_forward_w2_v[0] = 1'b0;"),
 'w2_fwd2':     (VC, "assign frs_forward_w2_v[1] = id_fp.decode.read_frs2 & (id_frs2 == float_rf_w2addr) & float_rf_w2en;", "assign frs_forward_w2_v[1] = 1'b0;"),
 'w2_fwd3':     (VC, "assign frs_forward_w2_v[2] = id_fp.decode.read_frs3 & (id_frs3 == float_rf_w2addr) & float_rf_w2en;", "assign frs_forward_w2_v[2] = 1'b0;"),
 'w2_fwd_addr': (VC, "assign frs_forward_w2_v[0] = id_fp.decode.read_frs1 & (id_frs1 == float_rf_w2addr) & float_rf_w2en;", "assign frs_forward_w2_v[0] = id_fp.decode.read_frs1 & (id_frs1 == float_rf_waddr) & float_rf_w2en;"),
 'w2_stall':    (VC, "& (mem_ctrl_r.write_frd | (fpu1_v_r & ~fpu_own_port_lp));", "& fpu1_v_r & ~fpu_own_port_lp;"),
 'sb_flw_off':  (VC, "{id_r.dual & (id_r.decode.write_frd | id_fsw_first) & ~id_first_done_r, id_fp.decode.read_frs3, id_fp.decode.read_frs2, id_fp.decode.read_frs1};", "{1'b0, id_fp.decode.read_frs3, id_fp.decode.read_frs2, id_fp.decode.read_frs1};"),
 'sb_flw_id':   (VC, "{(id_fsw_first ? id_r.instruction.rs2 : id_r.instruction.rd), id_fp.instruction[31:27],", "{(id_fsw_first ? id_r.instruction.rs2 : id_fp.instruction.rd), id_fp.instruction[31:27],"),
 'flw_rs1':     (DP, "    & (next_instr_i.rs1 != flw_rd)\n", ""),
 'flw_rs2':     (DP, "    & (next_instr_i.rs2 != flw_rd)\n", ""),
 'flw_rs3':     (DP, "    & ~(fp_reads_rs3 & (next_instr_i[31:27] == flw_rd))\n", ""),
 'flw_rd':      (DP, "    & (next_instr_i.rd != flw_rd);", "    ;"),
 'flw_fsw':     (DP, "wire flw_side = (instr_i ==? `RV32_FLW_S)", "wire flw_side = ((instr_i ==? `RV32_FLW_S) | (instr_i ==? `RV32_FSW_S))"),
 # the first of two instructions leaves ID without the second
 'first_twice': (VC, "else if (id_r.decode.is_fp_op | id_first_done_r) begin", "else if (id_r.decode.is_fp_op) begin"),
 'first_dual':  (VC, "      dual: id_r.dual & ~id_first_only,\n", "      dual: id_r.dual,\n"),
 'first_pc':    (VC, "pc_plus4: id_r.pc_plus4 + {id_first_done_r, 2'b00},", "pc_plus4: id_r.pc_plus4,"),
 'first_stay':  (VC, "      else if (id_en) begin\n        id_first_done_r <= 1'b0;", "      else if (1'b0) begin\n        id_first_done_r <= 1'b0;"),
 'first_stall': (VC, "else if (id_first_only & ~stall_all & ~flush) begin", "else if (id_first_only & ~flush) begin"),
 'first_req':   (VC, "wire memory_op_issued = id_remote_req_op & id_issue_int;", "wire memory_op_issued = id_remote_req_op & id_issue;"),
 'first_fp':    (VC, "assign id_first_only = id_r.dual & ~id_first_done_r & ~stall_id_int & stall_id_fp;", "assign id_first_only = id_r.dual & ~id_first_done_r & ~stall_id_int;"),
 'first_flw_dep': (VC, "    | float_dependency_first\n", ""),
 # these change speed only: the first instruction waits for the second again, the second
 # one for the load of the first, or a load that comes back for the FPU to be idle
 'first_never': (VC, "assign id_first_only = id_r.dual & ~id_first_done_r & ~stall_id_int & stall_id_fp;", "assign id_first_only = 1'b0;"),
 'first_mask':  (VC, "wire stall_id = (stall_id_int & ~id_first_done_r) | stall_id_fp;", "wire stall_id = stall_id_int | stall_id_fp;"),
 'w2_resp_wait': (VC, "    else if (fpu_float_v_lo & ~fpu_own_port_lp) begin", "    else if (fpu_float_v_lo) begin"),
 # FLW pairs that never form, or never leave ID together (the FLW always goes ahead alone)
 'flw_never':   (IC, ".flw_p(dual_issue_p >= 2)", ".flw_p(dual_issue_p > 2)"),
 'flw_split':   (VC, "  wire stall_id_fp = stall_depend_long_op_fp", "  wire stall_id_fp = (id_r.dual & id_r.decode.write_frd & ~id_first_done_r) | stall_depend_long_op_fp"),
 # the FP write port that the FPU shares with the loads (#804), built at level 1, where it is shared
 'p1_resp_fpu': (VC, "(flw_wb_ctrl_r.valid | (fpu_float_v_lo & ~fpu_own_port_lp))", "flw_wb_ctrl_r.valid", 1),
 'p1_fpu1_wait': (VC, "(mem_ctrl_r.write_frd | (fpu1_v_r & ~fpu_own_port_lp))", "mem_ctrl_r.write_frd", 1),
 'p1_fpu_port': (VC, "    else if (fpu_float_v_lo & ~fpu_own_port_lp) begin", "    else if (1'b0) begin", 1),
 'first_flw_own': (VC, "{id_r.dual & (id_r.decode.write_frd | id_fsw_first) & ~id_first_done_r, id_fp.decode.read_frs3,", "{id_r.dual & (id_r.decode.write_frd | id_fsw_first), id_fp.decode.read_frs3,"),
 # FSW pairs (level 3): the pair rule, the third read port, the checks of what the FSW stores
 'fsw_never':   (IC, ".fsw_p(dual_issue_p >= 3)", ".fsw_p(dual_issue_p > 3)", 3),
 'fsw_fma':     (DP, "wire fsw_side = (instr_i ==? `RV32_FSW_S) & ~fp_reads_rs3;", "wire fsw_side = (instr_i ==? `RV32_FSW_S);", 3),
 'fsw_port':    (VC, "(if_fsw_first ? instruction.rs2 : if_fp.instruction[31:27])", "if_fp.instruction[31:27]", 3),
 'fsw_port_en': (VC, "(id_n.fp.decode.read_frs3 | (fsw_pair_lp & id_n.dual & id_n.decode.read_frs2))", "id_n.fp.decode.read_frs3", 3),
 'fsw_data':    (VC, ".in(id_fsw_first ? float_rf_rdata[2] : float_rf_rdata[1])", ".in(float_rf_rdata[1])", 3),
 'fsw_sb':      (VC, "{id_r.dual & (id_r.decode.write_frd | id_fsw_first) & ~id_first_done_r,", "{id_r.dual & id_r.decode.write_frd & ~id_first_done_r,", 3),
 'fsw_sb_id':   (VC, "{(id_fsw_first ? id_r.instruction.rs2 : id_r.instruction.rd),", "{id_r.instruction.rd,", 3),
 'fsw_local':   (VC, "    |(id_fsw_first & id_rs2_equal_exe_load_rd & exe_r.decode.write_frd));", ");", 3),
 'fsw_first_dep': (VC, "    | float_dependency_first\n", "", 3),
 'fsw_clear_now': (VC, "    | (id_r.decode.is_fp_op\n        ? rs1_sb_clear_now\n        : frs2_sb_clear_now);", "    | (id_r.decode.is_fp_op\n        ? rs1_sb_clear_now\n        : (frs2_sb_clear_now & ~id_fsw_first));", 3),
 'fsw_split':   (VC, "  wire stall_id_fp = stall_depend_long_op_fp", "  wire stall_id_fp = (id_fsw_first & ~id_first_done_r) | stall_depend_long_op_fp", 3),
 # pointer bumps (level 4): the pair rule, what EXE gets, the two destinations through EXE and MEM
 'bump_never':  (IC, ".bump_p(dual_issue_p >= 4)", ".bump_p(dual_issue_p > 4)", 4),
 'bump_ptr':    (DP, "    & (next_instr_i.rs1 == instr_i.rs1);", ";", 4),
 'bump_instr':  (VC, "instruction: id_bump ? id_fp.instruction : id_r.instruction,", "instruction: id_r.instruction,", 4),
 'bump_wr':     (VC, "exe_n_decode.write_rd = id_r.decode.write_rd | id_bump;", "exe_n_decode.write_rd = id_r.decode.write_rd;", 4),
 'bump_lsu_rd': (VC, ",.exe_rd_i(exe_load_rd)", ",.exe_rd_i(exe_r.instruction.rd)", 4),
 'bump_score':  (VC, "    ? fp_exe_ctrl_r.rd\n    : exe_load_rd;", "    ? fp_exe_ctrl_r.rd\n    : exe_r.instruction.rd;", 4),
 'bump_frd':    (VC, "        rd_addr: mem_frd", "        rd_addr: mem_ctrl_r.rd_addr", 4),
 'bump_remote': (VC, "      if (exe_bump) begin\n        mem_ctrl_n.rd_addr = exe_r.instruction.rd;", "      if (1'b0) begin\n        mem_ctrl_n.rd_addr = exe_r.instruction.rd;", 4),
 'bump_local':  (VC, "local_load: local_load_in_exe & ~exe_bump,", "local_load: local_load_in_exe,", 4),
 'bump_int_load': (VC, "wire exe_int_load = exe_r.decode.write_rd & ~exe_bump;", "wire exe_int_load = exe_r.decode.write_rd;", 4),
 'bump_sb_dest': (VC, ",.dest_id_i(id_bump ? id_fp.instruction.rd : id_r.instruction.rd)", ",.dest_id_i(id_r.instruction.rd)", 4),
 'bump_sb_wr':  (VC, ",.op_writes_rf_i(id_r.decode.write_rd | id_bump)", ",.op_writes_rf_i(id_r.decode.write_rd)", 4),
 'bump_exe_cmp': (VC, "wire id_frs1_equal_exe_rd = (id_frs1 == exe_load_rd);", "wire id_frs1_equal_exe_rd = (id_frs1 == exe_r.instruction.rd);", 4),
 'bump_mem_cmp': (VC, "wire id_frs2_equal_mem_rd = (id_frs2 == mem_frd);", "wire id_frs2_equal_mem_rd = (id_frs2 == mem_ctrl_r.rd_addr);", 4),
 'bump_fsw_mem': (VC, "wire id_rs2_equal_mem_frd = bump_lp ? (id_rs2 == mem_frd) : id_rs2_equal_mem_rd;", "wire id_rs2_equal_mem_frd = id_rs2_equal_mem_rd;", 4),
 'bump_fsw_exe': (VC, "wire id_rs2_equal_exe_load_rd = bump_lp ? (id_rs2 == exe_load_rd) : id_rs2_equal_exe_rd;", "wire id_rs2_equal_exe_load_rd = id_rs2_equal_exe_rd;", 4),
 'bump_flw_dep': (VC, "{id_r.dual & (id_r.decode.write_frd | id_fsw_first) & ~id_first_done_r,", "{id_r.dual & ~id_bump & (id_r.decode.write_frd | id_fsw_first) & ~id_first_done_r,", 4),
 # this one only costs cycles: a reader of the ADDI's result waits as if it came from the load
 'bump_stall':  (VC, "    ((id_r.decode.read_rs1  & id_rs1_equal_exe_rd & exe_int_load & id_rs1_non_zero)", "    ((id_r.decode.read_rs1  & id_rs1_equal_exe_rd & exe_r.decode.write_rd & id_rs1_non_zero)", 4),
}
MODES = [('plain', 40), ('irq', 40), ('far', 24), ('nest', 24)]

def build(name):
    f, old, new = M[name][:3]
    level = M[name][3] if len(M[name]) > 3 else 2
    d = '%s/mut/%s' % (BUILD, name)
    shutil.rmtree(d, ignore_errors=True)
    shutil.copytree(V, d + '/v')
    s = open(os.path.join(V, f)).read()
    assert s.count(old) == 1, (name, s.count(old))
    open(os.path.join(d, 'v', f), 'w').write(s.replace(old, new))
    r = subprocess.run([HERE + '/build.sh', d, d + '/v', '+define+BSG_VANILLA_DUAL_ISSUE=%d' % level], capture_output=True, text=True)
    if r.returncode != 0 or not os.path.exists(d + '/sim'):
        return 'BUILD FAILED: ' + (r.stdout + r.stderr)[-300:]
    return None

def test(name):
    for mode, n in MODES:
        # the mutant's programs go to its own directory, which is removed afterwards
        d = '%s/mut/%s' % (BUILD, name)
        r = subprocess.run([sys.executable, HERE + '/run.py', mode, '1', str(n), '--sim', BUILD + '/new/sim', '--on', d + '/sim'],
                           capture_output=True, text=True, env=dict(os.environ, BUILD=d))
        last = [l for l in r.stdout.splitlines() if l.startswith('mode ')]
        # a runner that died has not caught anything
        if r.returncode not in (0, 1) or not last:
            return 'RUNNER FAILED in mode %s: %s' % (mode, (r.stdout + r.stderr)[-300:].replace('\n', ' | '))
        k = int(last[0].split(':')[1].split()[0])
        if k != 0:
            what = [l.strip() for l in r.stdout.splitlines() if l.startswith('   ')][:2]
            return 'caught in mode %s (%d of %d programs): %s' % (mode, k, n, ' / '.join(w[:150] for w in what))
        cover = [l for l in r.stdout.splitlines() if l.startswith(('no pairs were issued', 'no FLW pair left', 'no FSW pair left', 'no pointer bump'))]
        if cover:
            return 'caught in mode %s by the coverage check: %s' % (mode, cover[0])
    # the directed cases
    r = subprocess.run([sys.executable, HERE + '/cases.py', '--sim', BUILD + '/new/sim', '--on', d + '/sim'],
                       capture_output=True, text=True, env=dict(os.environ, BUILD=d))
    last = [l for l in r.stdout.splitlines() if ' cases: ' in l]
    if r.returncode not in (0, 1) or not last:
        return 'RUNNER FAILED in the cases: %s' % (r.stdout + r.stderr)[-300:].replace('\n', ' | ')
    k = int(last[0].split(':')[1].split()[0])
    if k != 0:
        what = [l.strip() for l in r.stdout.splitlines() if l.startswith('   ')][:1]
        return 'caught by the cases (%d of %s): %s' % (k, last[0].split()[0], ' / '.join(w[:150] for w in what))
    cover = [l for l in r.stdout.splitlines() if l.startswith('no pairs issued')]
    if cover:
        return 'caught by the coverage check of the cases: %s' % cover[0]
    return 'NOT CAUGHT'

if __name__ == '__main__':
    names = sys.argv[1:] or list(M)
    missed = []
    for n in names:
        res = build(n) or test(n)
        if not res.startswith('caught'): missed.append(n)
        print('%-12s %s' % (n, res[:180]))
        sys.stdout.flush()
        shutil.rmtree('%s/mut/%s' % (BUILD, n), ignore_errors=True)
    print('mutants: %d, caught %d, not caught: %s' % (len(names), len(names) - len(missed), ' '.join(missed)))
    sys.exit(0 if all(m == 'pair_branch' for m in missed) else 1)
