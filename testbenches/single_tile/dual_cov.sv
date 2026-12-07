// Dual-issue event counters, bound into vanilla_core when the RTL has dual issue (build.sh).
// Printed at the end with +cov as [DUALCOV]; the first counter is pairs issued. [DUALLEVEL] is
// the level of dual issue that the core was built with.
module tile_tb_dual_cov (input clk_i, input reset_i, input [31:0] level, input [54:0] ev);
  localparam n = 55;
  longint cnt [n];
  bit reset_seen = 0;
  always @(posedge clk_i) if (reset_i === 1'b1) reset_seen <= 1'b1;
  initial for (int i = 0; i < n; i++) cnt[i] = 0;
  always @(posedge clk_i) if (reset_seen && reset_i === 1'b0) for (int i = 0; i < n; i++) if (ev[i] === 1'b1) cnt[i] <= cnt[i] + 1;
  final if ($test$plusargs("cov")) begin
    $display("[DUALLEVEL] %0d", level);
    $write("[DUALCOV]");
    for (int i = 0; i < n; i++) $write(" %0d", cnt[i]);
    $write("\n");
  end
endmodule
bind vanilla_core tile_tb_dual_cov tile_tb_dual_cov_i (.clk_i(clk_i), .reset_i(reset_i), .level(dual_issue_p), .ev({
`ifdef TILE_TB_BUMP
   (mem_ctrl_r.write_rd & mem_ctrl_r.write_frd & int_remote_load_resp_force_i) // 54 a forced integer response while an FLW bump is in MEM
  ,(id_bump & stall_id & float_src_dependency[3])                          // 53 a pointer bump waits for the FLW's destination
  ,(id_bump & stall_id & int_dependency)                                    // 52 a pointer bump waits on the integer scoreboard
  ,(exe_bump & (has_forward_data_rs1[0] | has_forward_data_rs2[0]) & id_issue) // 51 the ADDI's result forwarded from EXE
  ,(exe_bump & lsu_dmem_v_lo & lsu_dmem_w_lo & ~stall_all)                  // 50 a pointer bump with a store to DMEM
  ,(exe_bump & lsu_remote_req_v_lo & ~stall_all)                            // 49 ... with a remote load or store
  ,(exe_bump & local_load_in_exe & ~stall_all)                              // 48 ... with an FLW from DMEM
  ,(id_bump & id_issue)                                                     // 47 pointer bumps issued
`else // RTL without pointer bumps
   8'b0
`endif
`ifdef TILE_TB_FSW_PAIR
  ,(id_r.dual & id_issue & id_fsw_first & (id_fp.instruction.rd == id_rs2)) // 46 FSW pair whose FP instruction writes what the FSW stores
  ,(exe_r.dual & exe_r.decode.read_frs2 & lsu_remote_req_v_lo & ~stall_all) // 45 an FSW and its FP instruction issued together, the FSW is remote
  ,(exe_r.dual & exe_r.decode.read_frs2 & lsu_dmem_v_lo & ~stall_all)       // 44 the same, the FSW is local
  ,(id_fsw_first & ~id_first_done_r & stall_id & (float_src_dependency[3] | frs2_sb_clear_now)) // 43 an FSW in front waits on the FP scoreboard
  ,(id_fsw_first & ~id_first_done_r & stall_id & local_load_in_exe & id_rs2_equal_exe_rd & exe_r.decode.write_frd) // 42 ... for a DMEM FLW in EXE
  ,(id_fsw_first & ~id_first_done_r & stall_id & stall_bypass_int)          // 41 ... for an FP result on its way to the regfile
  ,(id_first_only & id_fsw_first & ~stall_all & ~flush)                     // 40 an FSW leaves ID before its FP instruction
  ,(id_r.dual & id_issue & id_fsw_first)                                    // 39 FSW pairs issued
`else // RTL without FSW pairs
  ,8'b0
`endif
`ifdef TILE_TB_FP_W2
  ,(fdiv_fsqrt_yumi_li & float_rf_w2en & (fdiv_fsqrt_fflags_lo != '0) & (fpu_float_fflags_lo != '0)
    & ((fdiv_fsqrt_fflags_lo & fpu_float_fflags_lo) == '0))               // 38 the same, both with flags, and different ones
  ,(fdiv_fsqrt_yumi_li & float_rf_w2en)                                   // 37 an FDIV result written beside an FPU result
`else // RTL with one write port
  ,2'b0
`endif
  ,(fdiv_fsqrt_v_lo & fpu_float_v_lo)                                     // 36 an FDIV result and an FPU result in one cycle
`ifdef TILE_TB_FP_W2
  ,(id_first_only & id_r.decode.write_frd & ~stall_all & ~flush)          // 35 an FLW leaves ID before its FP instruction
  ,(float_rf_wen & float_rf_w2en & (float_rf_waddr == float_rf_w2addr))   // 34 both write ports for one register
  ,(id_r.dual & id_r.decode.write_frd & stall_id & float_dependency)      // 33 the FP instruction behind an FLW waits for the FP scoreboard
  ,(id_issue & (|frs_forward_w2_v) & (frs1_forward_v | frs2_forward_v | frs3_forward_v)) // 32 forwards from both write ports
  ,(id_issue & (|frs_forward_w2_v))                                       // 31 FP forward from the second write port
  ,(float_rf_w2en & float_remote_load_resp_force_i)                       // 30 second write port beside a forced response
  ,(float_rf_wen & float_rf_w2en)                                         // 29 both write ports in one cycle
`else // RTL with one write port
  ,7'b0
`endif
  ,(exe_r.dual & float_remote_load_in_exe & ~stall_all)                   // 28 an FLW and its FP instruction issued together, the FLW is remote
  ,(exe_r.dual & exe_r.decode.write_frd & local_load_in_exe & ~stall_all) // 27 the same, the FLW is local
  ,(id_r.dual & id_issue & id_r.decode.write_frd)                         // 26 FLW pairs issued
`ifdef TILE_TB_DUAL_FIRST
  ,(id_first_done_r & id_issue)                                           // 25 the second of two instructions leaves ID by itself
  ,(id_first_done_r & interrupt_ready & ~stall_all)                       // 24 interrupt taken between the two instructions of a pair
  ,(id_first_only & ~stall_all & ~flush)                                  // 23 the first of two instructions leaves ID by itself
`else // RTL in which the two always leave together
  ,3'b0
`endif
  ,(id_r.dual & id_issue & id_r.fp.decode.read_frs3)                      // 22 pair with an FMA
  ,(id_r.dual & id_issue & id_r.decode.is_store_op)                       // 21 pair with a store
  ,(id_r.dual & id_issue & id_r.decode.is_load_op)                        // 20 pair with a load
  ,(exe_r.dual & lsu_remote_req_v_lo & ~stall_all)                        // 19 pair whose integer half is a remote request
  ,(id_r.dual & (frs1_forward_v | frs2_forward_v | frs3_forward_v))       // 18 FP forward into a pair
  ,(id_r.dual & rs1_forward_v)                                            // 17 integer forward into a pair
  ,(id_r.dual & id_issue & (id_r.pc_plus4[3:2] == 2'd3))                  // 16 pair at line offset 2
  ,(id_r.dual & id_issue & (id_r.pc_plus4[3:2] == 2'd2))                  // 15 pair at line offset 1
  ,(id_r.dual & id_issue & (id_r.pc_plus4[3:2] == 2'd1))                  // 14 pair at line offset 0
  ,(~dual_en & icache0.lower_sign_out & ~decode.is_branch_op & ~decode.is_jal_op & id_en)  // 13 pair not formed (trace on or CSR in ID)
  ,(exe_r.dual & float_remote_load_resp_force_i)                          // 12 forced FP write-back with a pair in EXE
  ,(exe_r.dual & int_remote_load_resp_force_i)                            // 11 forced integer write-back with a pair in EXE
  ,(exe_r.dual & stall_all)                                               // 10 pair in EXE held by stall_all
  ,(id_r.dual & interrupt_ready & ~stall_all)                             // 9 interrupt taken with a pair in ID
  ,(exe_r.dual & interrupt_ready & ~stall_all)                            // 8 interrupt taken with a pair in EXE
  ,(id_r.dual & flush & ~interrupt_ready & ~stall_all)                    // 7 pair in ID flushed by a branch or jump
  ,(id_r.dual & stall_all)                                                // 6 pair in ID held by stall_all
  ,(id_r.dual & stall_id & (stall_depend_local_load | stall_depend_imul)) // 5
  ,(id_r.dual & stall_id & stall_depend_long_op)                          // 4
  ,(id_r.dual & stall_id & stall_bypass)                                  // 3 pair waits for an FP result
  ,(id_r.dual & stall_id & (stall_remote_req | stall_remote_credit))      // 2
  ,(id_r.dual & stall_id)                                                 // 1 pair stalled in ID
  ,(id_r.dual & id_issue)                                                 // 0 pairs issued (both instructions have left ID)
  }));
