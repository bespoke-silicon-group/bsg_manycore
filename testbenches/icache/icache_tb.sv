// Unit test of the icache's dual-issue marks (v/vanilla_bean/icache.sv, dual_issue_p = 1),
// for lines of 2, 4, 8 and 16 words.
//
// Two lines are written through the loader port, word by word, with several patterns of
//   addi a0,a0,1 (first of a pair)   fadd.s f1,f1,f2 (second of a pair)
//   beq x0,x0,-4 and jal x0,-4       (they keep the sign bit that the mark would use)
//   nop, and addi a0,a0,-1           (bit 31 is set, where a jal has its sign: still no mark)
// and rewritten with the next pattern. Then every word is read, and the lines are walked the
// way the core fetches (with the hint that the next read is sequential). Checked on each read:
//   - dual_o is set exactly for an addi that is followed by an fadd.s in the same line, never
//     in the last word of a line, and never when dual_en_i is 0;
//   - instr_o and next_instr_o are the words that were written;
//   - a backward branch and jal are still predicted taken, with the right target.
module icache_case #(parameter words_p = 4) (output bit done = 0);

  localparam logic [31:0] addi_lp = 32'h00150513;   // addi a0,a0,1
  localparam logic [31:0] fadd_lp = 32'h002080d3;   // fadd.s f1,f1,f2
  localparam logic [31:0] beq_lp  = 32'hfe000ee3;   // beq x0,x0,-4
  localparam logic [31:0] jal_lp  = 32'hffdff06f;   // jal x0,-4
  localparam logic [31:0] nop_lp  = 32'h00000013;
  localparam logic [31:0] neg_lp  = 32'hfff50513;   // addi a0,a0,-1

  logic clk = 0;
  always #5 clk = ~clk;

  logic reset = 1, v = 0, w = 0, hint = 0, en = 1;
  logic [21:0] pc = 0, wpc = 0;
  logic [31:0] wi = 0, ins, nxt;
  logic dual, miss, fl, bt;
  logic [21:0] pred, rpc;
  logic [31:0] mem [0:2*words_p-1];

  icache #(
    .icache_tag_width_p(12)
    ,.icache_entries_p(1024)
    ,.icache_block_size_in_words_p(words_p)
    ,.dual_issue_p(1)
  ) dut (
    .clk_i(clk)
    ,.network_reset_i(reset)
    ,.reset_i(reset)
    ,.v_i(v)
    ,.w_i(w)
    ,.flush_i(1'b0)
    ,.read_pc_plus4_i(hint)
    ,.w_pc_i(wpc)
    ,.w_instr_i(wi)
    ,.pc_i(pc)
    ,.jalr_prediction_i(22'h126)
    ,.instr_o(ins)
    ,.dual_en_i(en)
    ,.dual_o(dual)
    ,.next_instr_o(nxt)
    ,.pred_or_jump_addr_o(pred)
    ,.pc_r_o(rpc)
    ,.icache_miss_o(miss)
    ,.icache_flush_r_o(fl)
    ,.branch_predicted_taken_o(bt)
  );

  // the icache shows word a
  task automatic check(input int a);
    bit want;
    want = (a % words_p != words_p-1) && (mem[a][6:0] == 7'h13) && (mem[a+1] == fadd_lp);
    assert (!miss && rpc == a && !$isunknown({ins, dual}))
      else $fatal(1, "cache output words=%0d addr=%0d", words_p, a);
    assert (dual === want)
      else $fatal(1, "pair words=%0d addr=%0d got=%b want=%b", words_p, a, dual, want);
    if (mem[a][6:0] == 7'h13 || mem[a][6:0] == 7'h53)
      assert (ins == mem[a]) else $fatal(1, "instr_o words=%0d addr=%0d", words_p, a);
    if (want)
      assert (nxt == mem[a+1]) else $fatal(1, "next_instr_o words=%0d addr=%0d", words_p, a);
    if (mem[a] == beq_lp || mem[a] == jal_lp)
      assert (pred == 22'(a-1) && bt && !dual)
        else $fatal(1, "backward branch or jal words=%0d addr=%0d", words_p, a);
  endtask

  initial begin
    repeat (2) @(negedge clk);
    reset = 0;
    for (int phase = 0; phase < 8; phase++) begin
      // the pattern of this phase
      for (int i = 0; i < 2*words_p; i++) begin
        mem[i] = ((i + phase) % 2 == 0) ? addi_lp : fadd_lp;
        if (phase == 4 && i % words_p == 0) mem[i] = beq_lp;
        if (phase == 5 && i % words_p == 0) mem[i] = jal_lp;
        if (phase == 6) mem[i] = nop_lp;
        if (phase == 7) mem[i] = neg_lp;
      end
      // write both lines
      for (int i = 0; i < 2*words_p; i++) begin
        @(negedge clk);
        v = 1; w = 1; wpc = i; wi = mem[i];
      end
      @(negedge clk);
      v = 0; w = 0;
      // read every word, with and without the enable
      for (int a = 0; a < 2*words_p; a++) begin
        @(negedge clk);
        v = 1; pc = a; hint = 0;
        @(posedge clk);
        #1;
        check(a);
        en = 0;
        #1;
        assert (dual === 0) else $fatal(1, "enable mask words=%0d addr=%0d", words_p, a);
        en = 1;
      end
      // walk both lines as the core does: one or two words at a time, sequential-read hint on
      @(negedge clk);
      pc = 0; hint = 0;
      @(posedge clk);
      #1;
      check(0);
      begin
        int a;
        a = 0;
        while (a + 1 + int'(dual) < 2*words_p) begin
          a = a + 1 + int'(dual);
          @(negedge clk);
          pc = a; hint = 1;
          @(posedge clk);
          #1;
          check(a);
        end
      end
      @(negedge clk);
      v = 0;
    end
    $display("ICACHE PASS words=%0d", words_p);
    done = 1;
  end

endmodule

module icache_tb;
  wire [3:0] done;
  icache_case #(2)  c2  (done[0]);
  icache_case #(4)  c4  (done[1]);
  icache_case #(8)  c8  (done[2]);
  icache_case #(16) c16 (done[3]);
  initial begin
    wait (&done);
    $display("ALL ICACHE CHECKS PASS");
    $finish;
  end
  initial begin
    #100000;
    $fatal(1, "timeout");
  end
endmodule
