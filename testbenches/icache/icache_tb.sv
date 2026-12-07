// Unit test of the icache's dual-issue marks (v/vanilla_bean/icache.sv), for lines of 2, 4, 8
// and 16 words and for the four levels of dual issue: 1 = an FP instruction with the integer
// instruction before it, 2 = also with an FLW before it, 3 = also with an FSW before it (not
// with an FMA), 4 = also an FLW or FSW with an ADDI on its base register behind it.
//
// Two lines are written through the loader port, word by word, with one pattern after the
// other (the table in the initial block), each over the last one. Then every word is read,
// and the lines are walked the way the core fetches (with the hint that the next read is
// sequential). Checked on each read:
//   - dual_o is set exactly where the rule of dual_issue_pair.sv says (first_ok below), never
//     in the last word of a line, and never when dual_en_i is 0;
//   - instr_o and next_instr_o are the words that were written;
//   - a backward branch and jal are still predicted taken, with the right target.
module icache_case #(parameter words_p = 4, parameter level_p = 1) (output bit done = 0);

  localparam logic [31:0] addi_lp  = 32'h00150513;   // addi a0,a0,1
  localparam logic [31:0] fadd_lp  = 32'h002080d3;   // fadd.s f1,f1,f2
  localparam logic [31:0] beq_lp   = 32'hfe000ee3;   // beq x0,x0,-4: keeps the sign bit that the mark would use
  localparam logic [31:0] jal_lp   = 32'hffdff06f;   // jal x0,-4: the same
  localparam logic [31:0] nop_lp   = 32'h00000013;
  localparam logic [31:0] neg_lp   = 32'hfff50513;   // addi a0,a0,-1: bit 31 set, where a jal has its sign
  localparam logic [31:0] flw_lp   = 32'h00012087;   // flw f1,0(x2)
  localparam logic [31:0] fsub_lp  = 32'h085201d3;   // fsub.s f3,f4,f5: bits 31:27 are 1, but it has no rs3
  localparam logic [31:0] fsub1_lp = 32'h085081d3;   // fsub.s f3,f1,f5: reads f1
  localparam logic [31:0] fsub2_lp = 32'h081201d3;   // fsub.s f3,f4,f1: reads f1
  localparam logic [31:0] fsubd_lp = 32'h085200d3;   // fsub.s f1,f4,f5: writes f1
  localparam logic [31:0] fma_lp   = 32'h305201c3;   // fmadd.s f3,f4,f5,f6
  localparam logic [31:0] fma3_lp  = 32'h085201c3;   // fmadd.s f3,f4,f5,f1: reads f1
  localparam logic [31:0] fsw_lp   = 32'h00112027;   // fsw f1,0(x2): the first of a pair at level 3
  localparam logic [31:0] bump_lp  = 32'h00410113;   // addi x2,x2,4: bumps the pointer of flw_lp and fsw_lp at level 4

  // the patterns: two words that alternate, starting with the first or the second one, and
  // possibly another word at the start of each line
  localparam phases_lp = 21;
  localparam logic [phases_lp-1:0][31:0] first_lp = {
    flw_lp, fsw_lp, flw_lp,
    fsw_lp, fsw_lp,
    fsw_lp, flw_lp,  flw_lp,   flw_lp,   flw_lp,   flw_lp,  flw_lp,  flw_lp,
    neg_lp, nop_lp,  addi_lp,  addi_lp,  addi_lp,  addi_lp, addi_lp, addi_lp};
  localparam logic [phases_lp-1:0][31:0] second_lp = {
    addi_lp, bump_lp, bump_lp,
    fma3_lp, fma_lp,
    fsub_lp, fma3_lp, fma_lp,  fsubd_lp, fsub2_lp, fsub1_lp, fsub_lp, fsub_lp,
    neg_lp, nop_lp,  fadd_lp,  fadd_lp,  fadd_lp,  fadd_lp, fadd_lp, fadd_lp};
  localparam logic [phases_lp-1:0] start_second_lp = 21'b010_10_0100_1010_0010_1010;
  localparam logic [phases_lp-1:0][31:0] line_start_lp = {
    32'b0, 32'b0, 32'b0,
    32'b0, 32'b0,
    32'b0, 32'b0, 32'b0, 32'b0, 32'b0, 32'b0, 32'b0, 32'b0,
    32'b0, 32'b0, jal_lp, beq_lp, 32'b0, 32'b0, 32'b0, 32'b0};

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
    ,.dual_issue_p(level_p)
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

  // the rule of dual_issue_pair.sv, for the words used here: can first and next go together?
  function automatic bit first_ok(input logic [31:0] first, input logic [31:0] next);
    bit fma, fp;
    logic [4:0] rd;
    fma = (next[6:0] == 7'h43);
    fp = fma || (next[6:0] == 7'h53 && (next[31:25] == 7'h00 || next[31:25] == 7'h04));
    rd = first[11:7];
    // a pointer bump: an FLW or FSW (a word), and an ADDI on its base register
    if (level_p >= 4 && (first[6:0] == 7'h07 || first[6:0] == 7'h27) && first[14:12] == 3'b010
        && next[6:0] == 7'h13 && next[14:12] == 3'b000 && next[19:15] == first[19:15])
      return 1;
    if (!fp) return 0;
    if (first[6:0] == 7'h13) return 1;
    if (first[6:0] == 7'h07 && level_p >= 2)
      return next[19:15] != rd && next[24:20] != rd && next[11:7] != rd && !(fma && next[31:27] == rd);
    if (first[6:0] == 7'h27 && level_p >= 3)
      return !fma;
    return 0;
  endfunction

  // the icache shows word a
  task automatic check(input int a);
    bit want;
    want = (a % words_p != words_p-1) && first_ok(mem[a], mem[a+1]);
    assert (!miss && rpc == a && !$isunknown({ins, dual}))
      else $fatal(1, "cache output words=%0d level=%0d addr=%0d", words_p, level_p, a);
    assert (dual === want)
      else $fatal(1, "pair words=%0d level=%0d addr=%0d %h %h got=%b want=%b", words_p, level_p, a, mem[a], mem[a+1], dual, want);
    if (mem[a] == beq_lp || mem[a] == jal_lp)
      assert (pred == 22'(a-1) && bt && !dual)
        else $fatal(1, "backward branch or jal words=%0d level=%0d addr=%0d", words_p, level_p, a);
    else
      assert (ins == mem[a]) else $fatal(1, "instr_o words=%0d level=%0d addr=%0d", words_p, level_p, a);
    if (want)
      assert (nxt == mem[a+1]) else $fatal(1, "next_instr_o words=%0d level=%0d addr=%0d", words_p, level_p, a);
  endtask

  initial begin
    repeat (2) @(negedge clk);
    reset = 0;
    for (int phase = 0; phase < phases_lp; phase++) begin
      // the pattern of this phase
      for (int i = 0; i < 2*words_p; i++) begin
        mem[i] = ((i + int'(start_second_lp[phase])) % 2 == 0) ? first_lp[phase] : second_lp[phase];
        if (line_start_lp[phase] != 0 && i % words_p == 0) mem[i] = line_start_lp[phase];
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
        assert (dual === 0) else $fatal(1, "enable mask words=%0d level=%0d addr=%0d", words_p, level_p, a);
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
    $display("ICACHE PASS words=%0d level=%0d", words_p, level_p);
    done = 1;
  end

endmodule

module icache_tb;
  wire [15:0] done;
  for (genvar l = 1; l <= 4; l++) begin: level
    icache_case #(2,  l) c2  (done[4*(l-1)+0]);
    icache_case #(4,  l) c4  (done[4*(l-1)+1]);
    icache_case #(8,  l) c8  (done[4*(l-1)+2]);
    icache_case #(16, l) c16 (done[4*(l-1)+3]);
  end
  initial begin
    wait (&done);
    $display("ALL ICACHE CHECKS PASS");
    $finish;
  end
  initial begin
    #200000;
    $fatal(1, "timeout");
  end
endmodule
