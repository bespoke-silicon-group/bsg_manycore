/**
 *  icache.v
 *
 *  Instruction cache for manycore. 
 *
 *  05/11/2018, shawnless.xie@gmail.com
 *
 *  Diagram on branch target pre-computation logic:
 *  https://docs.google.com/presentation/d/1ZeRHYhqMHJQ0mRgDTilLuWQrZF7On-Be_KNNosgeW0c/edit#slide=id.g10d2e6febb9_1_0
 */

`include "bsg_vanilla_defines.svh"

module icache
  import bsg_vanilla_pkg::*;
  #(`BSG_INV_PARAM(icache_tag_width_p)
    , `BSG_INV_PARAM(icache_entries_p)
    , `BSG_INV_PARAM(icache_block_size_in_words_p) // block size is power of 2.
    , parameter dual_issue_p = 0
    , localparam icache_addr_width_lp=`BSG_SAFE_CLOG2(icache_entries_p/icache_block_size_in_words_p)
    , pc_width_lp=(icache_tag_width_p+`BSG_SAFE_CLOG2(icache_entries_p))
    , icache_block_offset_width_lp=`BSG_SAFE_CLOG2(icache_block_size_in_words_p)
  )
  (
    input clk_i
    , input network_reset_i
    , input reset_i

    // ctrl signal
    , input v_i
    , input w_i
    , input flush_i
    , input read_pc_plus4_i

    // icache write
    , input [pc_width_lp-1:0] w_pc_i
    , input [RV32_instr_width_gp-1:0] w_instr_i

    // icache read (by processor)
    , input [pc_width_lp-1:0] pc_i
    , input [pc_width_lp-1:0] jalr_prediction_i
    , output [RV32_instr_width_gp-1:0] instr_o
    // dual issue: instr_o and the instruction after it go to ID together
    , input dual_en_i
    , output dual_o
    , output [RV32_instr_width_gp-1:0] next_instr_o
    , output [pc_width_lp-1:0] pred_or_jump_addr_o
    , output [pc_width_lp-1:0] pc_r_o
    , output icache_miss_o
    , output icache_flush_r_o
    , output logic branch_predicted_taken_o
  );

  // localparam
  //
  localparam branch_pc_low_width_lp = (RV32_Bimm_width_gp+1);
  localparam jal_pc_low_width_lp    = (RV32_Jimm_width_gp+1);

  localparam branch_pc_high_width_lp = (pc_width_lp+2) - branch_pc_low_width_lp; 
  localparam jal_pc_high_width_lp    = (pc_width_lp+2) - jal_pc_low_width_lp;

  localparam icache_format_width_lp = `icache_format_width(icache_tag_width_p, icache_block_size_in_words_p);

  // declare icache entry struct.
  //
  `declare_icache_format_s(icache_tag_width_p, icache_block_size_in_words_p);

  // address decode
  //
  logic [icache_tag_width_p-1:0] w_tag;
  logic [icache_addr_width_lp-1:0] w_addr;
  logic [icache_block_offset_width_lp-1:0] w_block_offset;
  assign {w_tag, w_addr, w_block_offset} = w_pc_i;
  

  // Instantiate icache memory 
  //
  logic v_li;
  icache_format_s icache_data_li, icache_data_lo;
  logic [icache_addr_width_lp-1:0] icache_addr_li;

  bsg_mem_1rw_sync #(
    .width_p(icache_format_width_lp)
    ,.els_p(icache_entries_p/icache_block_size_in_words_p)
    ,.latch_last_read_p(1)
  ) imem_0 (
    .clk_i(clk_i)
    ,.reset_i(reset_i)
    ,.v_i(v_li)
    ,.w_i(w_i)
    ,.addr_i(icache_addr_li)
    ,.data_i(icache_data_li)
    ,.data_o(icache_data_lo)
  );

  assign icache_addr_li = w_i
    ? w_addr
    : pc_i[icache_block_offset_width_lp+:icache_addr_width_lp];


  //  Pre-compute the lower part of the jump address for JAL and BRANCH
  //  instruction
  //
  //  The width of the adder is defined by the Imm width +1.
  //
  //  Each entry keeps instruction bits [31:2] plus two bits for the target
  //  computed here: the sign of the branch/JAL immediate (also the branch
  //  prediction) and the carry-out of the lower sum. They replace bits [1:0],
  //  which are 2'b11 in every 32-bit RV32 instruction; reads restore 2'b11.
  //
  //  Refills and the loader also write words that are not instructions
  //  (padding, data), so force bits [1:0] to 2'b11 on the way in too. The
  //  branch/JAL check below then classifies the same word the decoder sees.
  //
  instruction_s w_instr;
  assign w_instr = {w_instr_i[RV32_instr_width_gp-1:2], 2'b11};
  wire write_branch_instr = w_instr.op ==? `RV32_BRANCH;
  wire write_jal_instr    = w_instr.op ==? `RV32_JAL_OP;
  
  // BYTE address computation
  wire [branch_pc_low_width_lp-1:0] branch_imm_val = `RV32_Bimm_13extract(w_instr);
  wire [branch_pc_low_width_lp-1:0] branch_pc_val = branch_pc_low_width_lp'({w_pc_i, 2'b0}); 
  
  wire [jal_pc_low_width_lp-1:0] jal_imm_val = `RV32_Jimm_21extract(w_instr);
  wire [jal_pc_low_width_lp-1:0] jal_pc_val = jal_pc_low_width_lp'({w_pc_i, 2'b0}); 
  
  logic [branch_pc_low_width_lp-1:0] branch_pc_lower_res;
  logic branch_pc_lower_cout;
  logic [jal_pc_low_width_lp-1:0] jal_pc_lower_res;
  logic jal_pc_lower_cout;
  
  assign {branch_pc_lower_cout, branch_pc_lower_res} = {1'b0, branch_imm_val} + {1'b0, branch_pc_val};
  assign {jal_pc_lower_cout,    jal_pc_lower_res   } = {1'b0, jal_imm_val}    + {1'b0, jal_pc_val   };
  
  
  // Inject the 2-BYTE (half) address, the LSB is ignored.
  instruction_s injected_instr;
  assign injected_instr = write_branch_instr
    ? `RV32_Bimm_12inject1(w_instr, branch_pc_lower_res)
    : (write_jal_instr
      ? `RV32_Jimm_20inject1(w_instr, jal_pc_lower_res)
      : w_instr);

  wire imm_sign = write_branch_instr
    ? branch_imm_val[RV32_Bimm_width_gp] 
    : jal_imm_val[RV32_Jimm_width_gp];

  wire pc_lower_cout = write_branch_instr
    ? branch_pc_lower_cout
    : jal_pc_lower_cout;

  // the word stored in the icache
  icache_instr_s w_icache_instr;
  assign w_icache_instr = '{
    instr31to2:  injected_instr[RV32_instr_width_gp-1:2]
    ,lower_sign: imm_sign
    ,lower_cout: pc_lower_cout
  };

  // buffered writes
  icache_instr_s [icache_block_size_in_words_p-2:0] buffered_instr_r;

  // the line that is written
  icache_instr_s [icache_block_size_in_words_p-1:0] w_line;
  assign w_line = {w_icache_instr, buffered_instr_r};

  if (dual_issue_p) begin: w_dual
    // Dual issue: an instruction and the next one in the line can be issued together (see
    // dual_issue_pair.sv). This is worked out here, as the line is written, and kept in
    // lower_sign of the first of the two. Only a branch and a JAL need their lower_sign, and
    // neither is ever the first of two.
    icache_instr_s [icache_block_size_in_words_p-1:0] w_line_dual;

    for (genvar i = 0; i < icache_block_size_in_words_p; i++) begin: wd
      instruction_s instr;
      assign instr = {w_line[i].instr31to2, 2'b11};
      wire needs_sign = (instr.op ==? `RV32_BRANCH) | (instr.op == `RV32_JAL_OP);

      logic dual;
      if (i == icache_block_size_in_words_p-1) begin: last
        assign dual = 1'b0; // the next instruction is in another line
      end
      else begin: pair
        dual_issue_pair #(
          .flw_p(dual_issue_p >= 2)
          ,.fsw_p(dual_issue_p >= 3)
          ,.bump_p(dual_issue_p >= 4)
        ) pair0 (
          .instr_i(instr)
          ,.next_instr_i({w_line[i+1].instr31to2, 2'b11})
          ,.dual_o(dual)
        );
      end

      assign w_line_dual[i] = '{
        instr31to2:  w_line[i].instr31to2
        ,lower_cout: w_line[i].lower_cout
        ,lower_sign: needs_sign ? w_line[i].lower_sign : dual
      };
    end

    assign icache_data_li = '{
      tag: w_tag
      ,instr: w_line_dual
    };
  end
  else begin: w_single
    assign icache_data_li = '{
      tag: w_tag
      ,instr: w_line
    };
  end

  // icache write counter
  logic [icache_block_offset_width_lp-1:0] write_count_r;
  always_ff @ (posedge clk_i) begin
    if (network_reset_i) begin
      write_count_r <= '0;
    end
    else begin
      if (v_i & w_i) begin
        write_count_r <= write_count_r + 1'b1;
      end
    end
  end

  logic write_en_buffer;
  logic write_en_icache;
  always_ff @ (posedge clk_i) begin
    if (write_en_buffer) begin
      buffered_instr_r[write_count_r] <= w_icache_instr;
    end
  end

  always_comb begin
    if (write_count_r == icache_block_size_in_words_p-1) begin
      write_en_buffer = 1'b0;
      write_en_icache = v_i & w_i;
    end
    else begin
      write_en_buffer = v_i & w_i;
      write_en_icache = 1'b0;
    end
  end

  // synopsys translate_off
  always_ff @ (negedge clk_i) begin
    if ((network_reset_i === 1'b0) & v_i & w_i) begin
      assert(write_count_r == w_block_offset) else $error("icache being written not in sequence.");
    end
  end
  // synopsys translate_on

  // Program counter
  logic [pc_width_lp-1:0] pc_r; 
  logic icache_flush_r;
  // Since imem has one cycle delay and we send next cycle's address, pc_n,
  // if the PC is not written, the instruction must not change.

  always_ff @ (posedge clk_i) begin
    if (reset_i) begin
      pc_r <= '0;
      icache_flush_r <= 1'b0;
    end
    else begin

      if (v_i & ~w_i) begin
        pc_r <= pc_i;
        icache_flush_r <= 1'b0;
      end
      else begin
        icache_flush_r <= flush_i;
      end
    end
  end

  assign icache_flush_r_o = icache_flush_r;


  // Energy-saving logic
  // - Don't read the icache if the current pc is not at the last word of the block, and 
  //   there is a hint from the next-pc logic that it is reading pc+4 next (no branch or jump).
  //   With dual issue the hint can mean pc+8, which is past the last word one word earlier.
  wire [icache_block_offset_width_lp:0] next_block_offset = pc_r[0+:icache_block_offset_width_lp] + 1'b1 + dual_o;
  assign v_li = w_i
    ? write_en_icache
    : (v_i & (next_block_offset[icache_block_offset_width_lp] | ~read_pc_plus4_i));


  // Merge the PC lower part and high part
  // BYTE operations
  instruction_s instr_out;
  // bits [1:0] were forced to 2'b11 on write and are not stored
  assign instr_out = {icache_data_lo.instr[pc_r[0+:icache_block_offset_width_lp]].instr31to2,2'b11};
  wire lower_sign_out = icache_data_lo.instr[pc_r[0+:icache_block_offset_width_lp]].lower_sign;
  wire lower_cout_out = icache_data_lo.instr[pc_r[0+:icache_block_offset_width_lp]].lower_cout;
  wire sel_pc    = ~(lower_sign_out ^ lower_cout_out); 
  wire sel_pc_p1 = (~lower_sign_out) & lower_cout_out; 

  logic [branch_pc_high_width_lp-1:0] branch_pc_high;
  logic [jal_pc_high_width_lp-1:0] jal_pc_high;

  assign branch_pc_high = pc_r[(branch_pc_low_width_lp-2)+:branch_pc_high_width_lp];
  assign jal_pc_high = pc_r[(jal_pc_low_width_lp-2)+:jal_pc_high_width_lp];

  logic [branch_pc_high_width_lp-1:0] branch_pc_high_out;
  logic [jal_pc_high_width_lp-1:0] jal_pc_high_out;


  // We are saving the carry-out when we are partially computing the
  // lower-portion jump addr, as we write to the icache.
  // When we are calculating the full jump addr, as we read back from the icache,
  // we decide how to propagate the carry to the upper portion of the jump
  // addr, using this table.
  // -------------------------------------------------------------
  // pc_lower_sign  pc_lower_cout  | pc_high-1  pc_high  pc_high+1
  // ------------------------------+------------------------------
  //   0              0            |            1                   
  //   0              1            |                     1
  //   1              0            | 1                                     
  //   1              1            |            1 
  // ------------------------------+------------------------------
  //
  always_comb begin
    if (sel_pc) begin
      branch_pc_high_out = branch_pc_high;
      jal_pc_high_out = jal_pc_high;
    end
    else if (sel_pc_p1) begin
      branch_pc_high_out = branch_pc_high + 1'b1;
      jal_pc_high_out = jal_pc_high + 1'b1;
    end
    else begin // sel_pc_n1
      branch_pc_high_out = branch_pc_high - 1'b1;
      jal_pc_high_out = jal_pc_high - 1'b1;
    end
  end

  wire is_jal_instr =  instr_out.op == `RV32_JAL_OP;
  wire is_jalr_instr = instr_out.op == `RV32_JALR_OP;
  wire is_branch_instr = instr_out.op ==? `RV32_BRANCH;

  // Dual issue: in an instruction that is not a branch or a JAL, lower_sign tells that it is
  // issued together with the next one in the line (see the write side).
  if (dual_issue_p) begin: r_dual
    assign dual_o = dual_en_i & lower_sign_out & ~is_branch_instr & ~is_jal_instr;
    assign next_instr_o = {icache_data_lo.instr[pc_r[0+:icache_block_offset_width_lp] + 1'b1].instr31to2, 2'b11};
  end
  else begin: r_single
    assign dual_o = 1'b0;
    assign next_instr_o = '0;
  end

  // these are bytes address
  logic [pc_width_lp+2-1:0] jal_pc;
  logic [pc_width_lp+2-1:0] branch_pc;
   
  assign branch_pc = {branch_pc_high_out, `RV32_Bimm_13extract(instr_out)};
  assign jal_pc = {jal_pc_high_out, `RV32_Jimm_21extract(instr_out)};

  // assign outputs.
  assign instr_o = instr_out;
  assign pc_r_o = pc_r;

  // this is word addr.
  assign pred_or_jump_addr_o = is_jal_instr
    ? jal_pc[2+:pc_width_lp]
    : (is_jalr_instr
      ? jalr_prediction_i
      : branch_pc[2+:pc_width_lp]);

  // the icache miss logic
  assign icache_miss_o = icache_data_lo.tag != pc_r[icache_block_offset_width_lp+icache_addr_width_lp+:icache_tag_width_p];
 
  // branch imm sign
  assign branch_predicted_taken_o = lower_sign_out;


endmodule

`BSG_ABSTRACT_MODULE(icache)
