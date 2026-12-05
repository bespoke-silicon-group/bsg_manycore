// Dual-issue event counters, bound into vanilla_core when the RTL has dual issue (build.sh).
// Printed at the end with +cov as [DUALCOV]; the first counter is pairs issued.
module tile_tb_dual_cov (input clk_i, input reset_i, input [25:0] ev);
  localparam n = 26;
  longint cnt [n];
  bit reset_seen = 0;
  always @(posedge clk_i) if (reset_i === 1'b1) reset_seen <= 1'b1;
  initial for (int i = 0; i < n; i++) cnt[i] = 0;
  always @(posedge clk_i) if (reset_seen && reset_i === 1'b0) for (int i = 0; i < n; i++) if (ev[i] === 1'b1) cnt[i] <= cnt[i] + 1;
  final if ($test$plusargs("cov")) begin
    $write("[DUALCOV]");
    for (int i = 0; i < n; i++) $write(" %0d", cnt[i]);
    $write("\n");
  end
endmodule
bind vanilla_core tile_tb_dual_cov tile_tb_dual_cov_i (.clk_i(clk_i), .reset_i(reset_i), .ev({
`ifdef TILE_TB_DUAL_FIRST
   (id_first_done_r & id_issue)                                           // 25 the second of two instructions leaves ID by itself
  ,(id_first_done_r & interrupt_ready & ~stall_all)                       // 24 interrupt taken between the two instructions of a pair
  ,(id_first_only & ~stall_all & ~flush)                                  // 23 the first of two instructions leaves ID by itself
`else // RTL in which the two always leave together
   3'b0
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
