/**
 *  icache.v
 *
 *  Instruction cache for manycore. 
 *
 *  05/11/2018, shawnless.xie@gmail.com
 *
 *  Diagram on branch target pre-computation logic:
 *  https://docs.google.com/presentation/d/1ZeRHYhqMHJQ0mRgDTilLuWQrZF7On-Be_KNNosgeW0c/edit#slide=id.g10d2e6febb9_1_0
 *
 *  Set associativity: icache_ways_p ways (a power of 2) share the
 *  icache_entries_p words. One RAM row holds a set, its ways side by side, and
 *  a write updates only the way it names through the RAM's bit mask. Each way
 *  stores the PC bits above the set index as its tag, and the way whose tag
 *  matches supplies the instruction. One way is the direct-mapped cache.
 *
 *  There are no valid bits: the loader writes every slot before the tile
 *  leaves reset, to the way named by the low tag bits. A network write while
 *  the tile runs goes there too, so its block must not be one that a refill
 *  has put in another way: it would hit in both. A refill goes to the way
 *  named by a 7-bit LFSR that advances once per refill; its period, 127, is
 *  prime, so blocks that fit in a set cannot lock into evicting each other.
 *
 *  The network can read the icache as well as write it. A read returns the
 *  word at a PC as it was written, with bits [1:0] = 2'b11, or 0 if no way
 *  holds that block; or, by slot (the PC bits below the tag), the word in a
 *  slot or its PC. A slot names a way the way a network write does: the slot
 *  bits above the set index, which a write of that PC takes from its tag. A
 *  read takes the RAM for a cycle and replaces the line at the RAM output, so
 *  the line of pc_r is read again before the core uses it; reread_o asks the
 *  core to stall until then.
 */

`include "bsg_vanilla_defines.svh"

module icache
  import bsg_vanilla_pkg::*;
  #(`BSG_INV_PARAM(icache_tag_width_p)
    , `BSG_INV_PARAM(icache_entries_p) // in words, across all ways
    , `BSG_INV_PARAM(icache_block_size_in_words_p) // block size is power of 2.
    , `BSG_INV_PARAM(icache_ways_p) // associativity, a power of 2
    , localparam icache_sets_lp=(icache_entries_p/icache_block_size_in_words_p/icache_ways_p)
    , icache_addr_width_lp=`BSG_SAFE_CLOG2(icache_sets_lp)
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
    , input [pc_width_lp-1:0] w_pc_i // also the PC of a network read
    , input [RV32_instr_width_gp-1:0] w_instr_i
    , input w_refill_i // the write is a refill after a miss, not a network write

    // icache read (by network): what net_read_kind_i asks for at w_pc_i, the next cycle
    , input net_read_i
    , input icache_read_e net_read_kind_i
    , output [RV32_instr_width_gp-1:0] net_data_o
    , output reread_o

    // icache read (by processor)
    , input [pc_width_lp-1:0] pc_i
    , input [pc_width_lp-1:0] jalr_prediction_i
    , output [RV32_instr_width_gp-1:0] instr_o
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

  // each way stores the PC bits above the set index
  localparam icache_stored_tag_width_lp = pc_width_lp - icache_addr_width_lp - icache_block_offset_width_lp;
  localparam lg_icache_ways_lp = `BSG_SAFE_CLOG2(icache_ways_p);

  localparam icache_format_width_lp = `icache_format_width(icache_stored_tag_width_lp, icache_block_size_in_words_p);

  // declare icache entry struct.
  //
  `declare_icache_format_s(icache_stored_tag_width_lp, icache_block_size_in_words_p);

  // address decode
  //
  logic [icache_stored_tag_width_lp-1:0] w_tag;
  logic [icache_addr_width_lp-1:0] w_addr;
  logic [icache_block_offset_width_lp-1:0] w_block_offset;
  assign {w_tag, w_addr, w_block_offset} = w_pc_i;
  

  // Instantiate icache memory, one row per set
  //
  logic v_li;
  logic [lg_icache_ways_lp-1:0] write_way;
  icache_format_s icache_data_li;
  icache_format_s [icache_ways_p-1:0] icache_data_lo;
  logic [icache_addr_width_lp-1:0] icache_addr_li;

  if (icache_ways_p == 1) begin: dm
    bsg_mem_1rw_sync #(
      .width_p(icache_format_width_lp)
      ,.els_p(icache_sets_lp)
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
  end
  else begin: sa
    // a write replaces only the way it names
    logic [icache_ways_p*icache_format_width_lp-1:0] w_mask_li;
    bsg_expand_bitmask #(
      .in_width_p(icache_ways_p)
      ,.expand_p(icache_format_width_lp)
    ) way_mask (
      .i(icache_ways_p'(1) << write_way)
      ,.o(w_mask_li)
    );

    bsg_mem_1rw_sync_mask_write_bit #(
      .width_p(icache_ways_p*icache_format_width_lp)
      ,.els_p(icache_sets_lp)
      ,.latch_last_read_p(1)
    ) imem_0 (
      .clk_i(clk_i)
      ,.reset_i(reset_i)
      ,.v_i(v_li)
      ,.w_i(w_i)
      ,.addr_i(icache_addr_li)
      ,.data_i({icache_ways_p{icache_data_li}})
      ,.w_mask_i(w_mask_li)
      ,.data_o(icache_data_lo)
    );
  end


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

  assign icache_data_li = '{
    tag: w_tag
    ,instr: {w_icache_instr, buffered_instr_r}
  };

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


  // The RAM output holds the line of pc_r, except after a network read. Read
  // that line again at the first cycle the RAM is not written, unless the core
  // reads a new pc_r itself.
  logic reread_r;
  always_ff @ (posedge clk_i) begin
    if (reset_i) begin
      reread_r <= 1'b0;
    end
    else if (net_read_i) begin
      reread_r <= 1'b1;
    end
    else if (~w_i) begin
      reread_r <= 1'b0;
    end
  end

  assign reread_o = reread_r;

  assign icache_addr_li = (w_i | net_read_i)
    ? w_addr
    : (v_i
      ? pc_i[icache_block_offset_width_lp+:icache_addr_width_lp]
      : pc_r[icache_block_offset_width_lp+:icache_addr_width_lp]);


  // Energy-saving logic
  // - Don't read the icache if the current pc is not at the last word of the block, and 
  //   there is a hint from the next-pc logic that it is reading pc+4 next (no branch or jump).
  assign v_li = w_i
    ? write_en_icache
    : (net_read_i | reread_r | (v_i & ((&pc_r[0+:icache_block_offset_width_lp]) | ~read_pc_plus4_i)));


  // Tag compare and way select: each way picks its word while its tag is
  // compared, and the first way that hits supplies the instruction.
  logic [icache_ways_p-1:0] hit;
  icache_instr_s [icache_ways_p-1:0] way_instr;
  for (genvar i = 0; i < icache_ways_p; i++) begin: lookup
    assign hit[i] = icache_data_lo[i].tag == pc_r[icache_block_offset_width_lp+icache_addr_width_lp+:icache_stored_tag_width_lp];
    assign way_instr[i] = icache_data_lo[i].instr[pc_r[0+:icache_block_offset_width_lp]];
  end

  icache_instr_s read_instr;
  always_comb begin
    read_instr = way_instr[icache_ways_p-1];
    for (integer i = icache_ways_p-2; i >= 0; i--) begin
      if (hit[i]) begin
        read_instr = way_instr[i];
      end
    end
  end


  // Replacement: a refill writes the way the LFSR names and advances the LFSR;
  // a network write goes to the way named by the low tag bits.
  localparam lfsr_width_lp = 7;

  if (icache_ways_p == 1) begin: dm_way
    assign write_way = '0;
  end
  else begin: sa_way
    logic [lfsr_width_lp-1:0] lfsr_lo;
    bsg_lfsr #(
      .width_p(lfsr_width_lp)
      ,.xor_mask_p(7'h60) // x^7 + x^6 + 1
    ) victim_lfsr (
      .clk(clk_i)
      ,.reset_i(reset_i)
      ,.yumi_i(write_en_icache & w_refill_i)
      ,.o(lfsr_lo)
    );

    assign write_way = w_refill_i ? lfsr_lo[0+:lg_icache_ways_lp] : w_tag[0+:lg_icache_ways_lp];
  end


  // Merge the PC lower part and high part
  // BYTE operations
  instruction_s instr_out;
  // bits [1:0] were forced to 2'b11 on write and are not stored
  assign instr_out = {read_instr.instr31to2,2'b11};
  wire lower_sign_out = read_instr.lower_sign;
  wire lower_cout_out = read_instr.lower_cout;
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
  assign icache_miss_o = ~(|hit);
 
  // branch imm sign
  assign branch_predicted_taken_o = lower_sign_out;


  // Network read of net_pc_r: a PC, or through the window a slot. The PC bits
  // below the stored tag (the set and the offset) pick the word in each way.
  // A read by PC takes the way whose tag matches, if any; a read by slot takes
  // the way the slot bits above the set index name. The word there belongs to
  // the PC made of that way's tag and the set and offset. The pre-computation
  // replaced a branch/JAL immediate with the low bits of the target; subtract
  // the low bits of that PC to get the word as it was written.
  logic [pc_width_lp-1:0] net_pc_r;
  icache_read_e net_kind_r;
  always_ff @ (posedge clk_i) begin
    if (net_read_i) begin
      net_pc_r <= w_pc_i;
      net_kind_r <= net_read_kind_i;
    end
  end

  localparam net_low_width_lp = icache_addr_width_lp + icache_block_offset_width_lp;

  logic [icache_ways_p-1:0] net_way_hit;
  for (genvar i = 0; i < icache_ways_p; i++) begin: net_lookup
    assign net_way_hit[i] = icache_data_lo[i].tag == net_pc_r[net_low_width_lp+:icache_stored_tag_width_lp];
  end
  wire net_hit = |net_way_hit;

  icache_format_s net_line;
  if (icache_ways_p == 1) begin: net_dm
    assign net_line = icache_data_lo[0];
  end
  else begin: net_sa
    wire [icache_ways_p-1:0] net_way = (net_kind_r == e_icache_read_pc)
      ? net_way_hit
      : (icache_ways_p'(1) << net_pc_r[net_low_width_lp+:lg_icache_ways_lp]);
    always_comb begin
      net_line = '0;
      for (integer i = 0; i < icache_ways_p; i++) begin
        if (net_way[i]) begin
          net_line = icache_data_lo[i];
        end
      end
    end
  end

  wire [pc_width_lp-1:0] net_slot_pc = {net_line.tag, net_pc_r[0+:net_low_width_lp]};

  icache_instr_s net_word;
  assign net_word = net_line.instr[net_pc_r[0+:icache_block_offset_width_lp]];

  instruction_s net_instr;
  assign net_instr = {net_word.instr31to2, 2'b11};

  wire [branch_pc_low_width_lp-1:0] net_branch_imm = `RV32_Bimm_13extract(net_instr) - branch_pc_low_width_lp'({net_slot_pc, 2'b0});
  wire [jal_pc_low_width_lp-1:0] net_jal_imm = `RV32_Jimm_21extract(net_instr) - jal_pc_low_width_lp'({net_slot_pc, 2'b0});

  instruction_s net_written;
  assign net_written = (net_instr.op ==? `RV32_BRANCH)
    ? `RV32_Bimm_12inject1(net_instr, net_branch_imm)
    : ((net_instr.op ==? `RV32_JAL_OP)
      ? `RV32_Jimm_20inject1(net_instr, net_jal_imm)
      : net_instr);

  assign net_data_o = (net_kind_r == e_icache_read_slot_pc)
    ? RV32_instr_width_gp'({net_slot_pc, 2'b00})
    : (((net_kind_r == e_icache_read_pc) & ~net_hit)
      ? '0
      : net_written);


  // synopsys translate_off
  initial begin
    assert (`BSG_IS_POW2(icache_ways_p))
      else $error("[BSG_ERROR][ICACHE] icache_ways_p (%0d) must be a power of 2.", icache_ways_p);
    // the victim LFSR never reaches zero, so all 7 bits would never pick way 0
    assert (lg_icache_ways_lp < lfsr_width_lp)
      else $error("[BSG_ERROR][ICACHE] icache_ways_p (%0d) must be at most 64.", icache_ways_p);
    assert (icache_sets_lp >= 2)
      else $error("[BSG_ERROR][ICACHE] icache needs at least 2 sets: entries=%0d, block=%0d, ways=%0d.",
        icache_entries_p, icache_block_size_in_words_p, icache_ways_p);
  end

  // A block must never be in two ways. A refill that duplicates one shows up
  // when the core refetches the missed PC. The RAM outputs hold a set once
  // there has been a read since reset.
  logic read_since_reset_r;
  always_ff @ (posedge clk_i) begin
    read_since_reset_r <= ~reset_i & (read_since_reset_r | (~w_i & v_li));
  end

  always_ff @ (negedge clk_i) begin
    if ((reset_i === 1'b0) & ~w_i & read_since_reset_r) begin
      assert ($countones(hit) <= 1)
        else $error("[BSG_ERROR][ICACHE] pc=%h hits in more than one way (%b).", {pc_r, 2'b00}, hit);
    end
  end

  always_ff @ (negedge clk_i) begin
    if (network_reset_i === 1'b0) begin
      assert (~(net_read_i & (v_i | w_i)))
        else $error("[BSG_ERROR][ICACHE] a network read must have the RAM to itself.");
    end
  end
  // synopsys translate_on

endmodule

`BSG_ABSTRACT_MODULE(icache)
