// Four-state checks for the single-tile testbench, bound into vanilla_core. They are built
// in with SIM=vcs only: there is no X in Verilator.
// After reset, nothing the core acts on may be X: the address of an icache read, a register
// write, a remote request, the dual-issue flag. A field that is not in use may be X and is
// not checked: the data written to x0, the store data of a load request. The dual-issue flag
// of the icache is X at the first read after reset, when the icache output is not used yet
// (reset_down picks the PC and ID is cleared); that is counted, not an error.
module tile_tb_xcheck
  import bsg_vanilla_pkg::*;
  #(parameter pc_width_p = 22)
  (input clk_i, input reset_i
  ,input icache_v, input icache_w, input [pc_width_p-1:0] pc_n
  ,input reset_down, input dual, input id_dual, input exe_dual, input id_first_done
  ,input int_w, input float_w, input float_w2
  ,input [4:0] int_addr, input [4:0] float_addr, input [4:0] float_addr2
  ,input [31:0] int_data, input [32:0] float_data, input [32:0] float_data2
  ,input req_v, input remote_req_s req);

  integer samples = 0, startup_unknown_pair = 0;
  always @(negedge clk_i) if (!reset_i) begin
    samples++;
    assert (!$isunknown({icache_v, icache_w, int_w, float_w, float_w2, req_v, id_dual, exe_dual, id_first_done})) else $fatal(1, "[XFAIL] control");
    if (icache_v && !icache_w) begin
      assert (!$isunknown(pc_n)) else $fatal(1, "[XFAIL] fetch pc=%h", pc_n);
      if (reset_down && $isunknown(dual)) startup_unknown_pair++;
      else assert (!$isunknown(dual)) else $fatal(1, "[XFAIL] dual=%b", dual);
    end
    if (int_w) begin
      assert (!$isunknown(int_addr)) else $fatal(1, "[XFAIL] int write address");
      if (int_addr != 0) assert (!$isunknown(int_data)) else $fatal(1, "[XFAIL] int write data");
    end
    if (float_w) assert (!$isunknown({float_addr, float_data})) else $fatal(1, "[XFAIL] float write");
    if (float_w2) assert (!$isunknown({float_addr2, float_data2})) else $fatal(1, "[XFAIL] float write, second port");
    if (req_v) begin
      assert (!$isunknown({req.write_not_read, req.is_amo_op, req.is_uncached_op, req.is_cache_op, req.load_info, req.reg_id, req.addr}))
        else $fatal(1, "[XFAIL] request control/address");
      if (req.write_not_read || req.is_amo_op) assert (!$isunknown({req.data, req.mask})) else $fatal(1, "[XFAIL] request write data");
      if (req.is_amo_op) assert (!$isunknown(req.amo_type)) else $fatal(1, "[XFAIL] AMO op");
      if (req.is_cache_op) assert (!$isunknown(req.cbo_type)) else $fatal(1, "[XFAIL] CBO op");
    end
  end
  final $display("[XCHECK] samples=%0d startup_unknown_pair=%0d", samples, startup_unknown_pair);
endmodule

bind vanilla_core tile_tb_xcheck #(.pc_width_p(pc_width_lp)) tile_tb_xcheck_i
  (.clk_i(clk_i), .reset_i(reset_i)
  ,.icache_v(icache_v_li), .icache_w(icache_w_li), .pc_n(pc_n), .reset_down(reset_down)
`ifdef TILE_TB_DUAL_ISSUE
  ,.dual(dual), .id_dual(id_r.dual), .exe_dual(exe_r.dual)
`else // a reference revision without dual issue
  ,.dual(1'b0), .id_dual(1'b0), .exe_dual(1'b0)
`endif
`ifdef TILE_TB_DUAL_FIRST
  ,.id_first_done(id_first_done_r)
`else // a revision in which the two instructions of a pair always leave ID together
  ,.id_first_done(1'b0)
`endif
  ,.int_w(int_rf_wen), .float_w(float_rf_wen)
  ,.int_addr(int_rf_waddr), .float_addr(float_rf_waddr)
  ,.int_data(int_rf_wdata), .float_data(float_rf_wdata)
`ifdef TILE_TB_FP_W2
  ,.float_w2(float_rf_w2en), .float_addr2(float_rf_w2addr), .float_data2(float_rf_w2data)
`else // RTL with one write port
  ,.float_w2(1'b0), .float_addr2(5'b0), .float_data2(33'b0)
`endif
  ,.req_v(remote_req_v_o), .req(remote_req_o));
