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
 *  matches supplies the instruction. One way is the direct-mapped cache, with
 *  nothing added to its RAM or logic.
 *
 *  There are no valid bits: the loader writes every slot before the tile
 *  leaves reset, to the way named by the low tag bits. Network writes are for
 *  initialization only.
 *
 *  Replacement is true LRU. With more than one way, each RAM row also holds
 *  the order in which the set's ways were used, one bit per pair of ways:
 *  ways*(ways-1)/2 bits, so 1 for 2 ways and 6 for 4. A refill goes to the
 *  least recently used way. A hit that changes the order queues a write of
 *  the new order, through the bit mask, which goes to the RAM in the next
 *  cycle the core does not use it; a read of a set with a queued order uses
 *  the queued one. The queue holds two writes: while it is full, lru_stall_o
 *  stalls the core so that one drains, and while it is not empty, lru_busy_o
 *  holds off network writes. A network write resets the order of its set to
 *  way 0 most recent, ..., way ways-1 least recent.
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

    // with more than one way: the core must stall (lru_stall_o) while LRU order
    // writes wait to be written, and must not write the icache (lru_busy_o)
    , output lru_stall_o
    , output lru_busy_o

    // icache write
    , input [pc_width_lp-1:0] w_pc_i
    , input [RV32_instr_width_gp-1:0] w_instr_i
    , input w_refill_i // the write is a refill after a miss, not a network write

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
  icache_format_s icache_data_li;
  icache_format_s [icache_ways_p-1:0] icache_data_lo;
  logic [icache_addr_width_lp-1:0] icache_addr_li;

  // declared here for the LRU logic below
  logic [pc_width_lp-1:0] pc_r;
  logic [icache_ways_p-1:0] hit;
  logic write_en_icache;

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

    assign lru_stall_o = 1'b0;
    assign lru_busy_o = 1'b0;
  end
  else begin: sa
    // The LRU order of a set: for each pair of ways i < j, in the order
    // (0,1), (0,2), ..., (1,2), ..., one bit that is 1 if way j was used more
    // recently than way i.
    localparam lru_width_lp = icache_ways_p*(icache_ways_p-1)/2;
    localparam ways_width_lp = icache_ways_p*icache_format_width_lp;

    // The least recently used way of an order, one-hot. An order the logic
    // cannot reach (a cycle) gives the lowest such way, or way 0.
    function automatic logic [icache_ways_p-1:0] lru_way(input logic [lru_width_lp-1:0] order);
      logic [icache_ways_p-1:0] oldest;
      integer k;
      oldest = '1;
      k = 0;
      for (integer i = 0; i < icache_ways_p; i++) begin
        for (integer j = i+1; j < icache_ways_p; j++) begin
          if (order[k]) oldest[j] = 1'b0;
          else oldest[i] = 1'b0;
          k++;
        end
      end
      lru_way = '0;
      for (integer i = icache_ways_p-1; i >= 0; i--) begin
        if (oldest[i]) lru_way = icache_ways_p'(1) << i;
      end
      if (oldest == '0) lru_way = icache_ways_p'(1);
    endfunction

    // The order after a use of the way that is set in used (one-hot).
    function automatic logic [lru_width_lp-1:0] lru_use(input logic [lru_width_lp-1:0] order,
                                                         input logic [icache_ways_p-1:0] used);
      integer k;
      k = 0;
      for (integer i = 0; i < icache_ways_p; i++) begin
        for (integer j = i+1; j < icache_ways_p; j++) begin
          lru_use[k] = used[j] | (order[k] & ~used[i]);
          k++;
        end
      end
    endfunction

    // Queued LRU order writes, oldest in entry 0. A RAM read that hits and
    // changes its set's order queues the new order in the next cycle; the
    // oldest queued order goes to the RAM in a cycle the core does not use it.
    logic read_r; // the RAM outputs hold a set read in the previous cycle
    logic [1:0] q_v_r;
    logic [1:0][icache_addr_width_lp-1:0] q_addr_r;
    logic [1:0][lru_width_lp-1:0] q_order_r;
    // the order of the set the RAM outputs hold, for a refill of that set
    logic [lru_width_lp-1:0] lru_r;

    logic [lru_width_lp+ways_width_lp-1:0] ram_data_lo;
    assign icache_data_lo = ram_data_lo[0+:ways_width_lp];

    // The RAM outputs hold the set at pc_r. A queued order for it is newer.
    wire [icache_addr_width_lp-1:0] read_addr = pc_r[icache_block_offset_width_lp+:icache_addr_width_lp];
    wire [lru_width_lp-1:0] lru_read = (q_v_r[1] & (q_addr_r[1] == read_addr))
      ? q_order_r[1]
      : ((q_v_r[0] & (q_addr_r[0] == read_addr))
        ? q_order_r[0]
        : ram_data_lo[ways_width_lp+:lru_width_lp]);
    wire [lru_width_lp-1:0] lru_hit = lru_use(lru_read, hit);

    // A refill takes the least recently used way and makes it the most
    // recent; a network write takes the way the low tag bits name and resets
    // the order.
    wire [icache_ways_p-1:0] victim = lru_way(lru_r);
    wire [lru_width_lp-1:0] lru_refill = lru_use(lru_r, victim);
    wire [icache_ways_p-1:0] write_way = w_refill_i
      ? victim
      : (icache_ways_p'(1) << w_tag[0+:lg_icache_ways_lp]);

    // a network write to the set in this cycle resets its order instead
    wire q_push = read_r & (|hit) & (lru_hit != lru_read)
      & ~(write_en_icache & (w_addr == read_addr));
    wire q_pop = q_v_r[0] & ~v_li;
    // the valid entries are always 00, 01 or 11
    wire [1:0] q_v_popped = q_pop ? {1'b0, q_v_r[1]} : q_v_r;

    always_ff @ (posedge clk_i) begin
      if (reset_i) begin
        read_r <= 1'b0;
        q_v_r <= '0;
      end
      else begin
        read_r <= v_li & ~w_i;
        // shift out a written order, then add a new one after the others
        q_v_r <= q_push ? {q_v_popped[0], 1'b1} : q_v_popped;
      end

      if (q_pop) begin
        q_addr_r[0] <= q_addr_r[1];
        q_order_r[0] <= q_order_r[1];
      end
      if (q_push) begin
        if (~q_v_popped[0]) begin
          q_addr_r[0] <= read_addr;
          q_order_r[0] <= lru_hit;
        end
        else begin
          q_addr_r[1] <= read_addr;
          q_order_r[1] <= lru_hit;
        end
      end

      // after a read, the order with its hit, if any (lru_hit is lru_read on a miss)
      if (read_r) begin
        lru_r <= lru_hit;
      end
      else if (write_en_icache & w_refill_i) begin
        lru_r <= lru_refill;
      end
    end

    assign lru_stall_o = q_v_r[1];
    assign lru_busy_o = q_v_r[0];

    // A write replaces only the way it names, and the order. An order write
    // replaces only the order.
    logic [ways_width_lp-1:0] way_mask_li;
    bsg_expand_bitmask #(
      .in_width_p(icache_ways_p)
      ,.expand_p(icache_format_width_lp)
    ) way_mask (
      .i(q_pop ? '0 : write_way)
      ,.o(way_mask_li)
    );

    bsg_mem_1rw_sync_mask_write_bit #(
      .width_p(lru_width_lp+ways_width_lp)
      ,.els_p(icache_sets_lp)
      ,.latch_last_read_p(1)
    ) imem_0 (
      .clk_i(clk_i)
      ,.reset_i(reset_i)
      ,.v_i(v_li | q_pop)
      ,.w_i(w_i | q_pop)
      ,.addr_i(q_pop ? q_addr_r[0] : icache_addr_li)
      ,.data_i({(q_pop ? q_order_r[0] : (w_refill_i ? lru_refill : '0)), {icache_ways_p{icache_data_li}}})
      ,.w_mask_i({{lru_width_lp{1'b1}}, way_mask_li})
      ,.data_o(ram_data_lo)
    );

    // synopsys translate_off
    always_ff @ (negedge clk_i) begin
      if (reset_i === 1'b0) begin
        assert (~(q_push & q_v_r[1] & ~q_pop))
          else $error("[BSG_ERROR][ICACHE] LRU order queue overflow.");
        assert (~(q_v_r[0] & v_li & w_i))
          else $error("[BSG_ERROR][ICACHE] write while LRU orders wait to be written.");
        // a refill picks its victim from the order of the set the RAM outputs hold
        assert (~(write_en_icache & w_refill_i) | (w_addr == read_addr))
          else $error("[BSG_ERROR][ICACHE] refill of set %0d while the RAM outputs hold set %0d.", w_addr, read_addr);
      end
    end

    // Reference model: when each way of each set was last used (a hit after a
    // RAM read, or a write), in a count of those events. A refill must take
    // the way used longest ago. Ways start, and network writes leave them, in
    // the order of the all-zero LRU state: way 0 most recent.
    longint unsigned last_use [icache_sets_lp-1:0][icache_ways_p-1:0];
    longint unsigned uses;
    initial begin
      for (integer s = 0; s < icache_sets_lp; s++)
        for (integer w = 0; w < icache_ways_p; w++)
          last_use[s][w] = icache_ways_p-1-w;
      uses = icache_ways_p;
    end

    always_ff @ (negedge clk_i) begin
      if ((reset_i === 1'b0) & read_r & (|hit)) begin
        for (integer w = 0; w < icache_ways_p; w++)
          if (hit[w]) last_use[read_addr][w] = uses;
        uses++;
      end
      if ((network_reset_i === 1'b0) & write_en_icache) begin
        if (w_refill_i) begin
          for (integer w = 0; w < icache_ways_p; w++)
            assert (victim[w] | (last_use[w_addr][w] > last_use[w_addr][$clog2(victim)]))
              else $error("[BSG_ERROR][ICACHE] refill of set %0d takes way %0d, but way %0d was used less recently.",
                w_addr, $clog2(victim), w);
          last_use[w_addr][$clog2(victim)] = uses;
          uses++;
        end
        else begin
          for (integer w = 0; w < icache_ways_p; w++)
            last_use[w_addr][w] = uses + icache_ways_p-1-w;
          uses += icache_ways_p;
        end
      end
    end
    // synopsys translate_on
  end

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
  assign v_li = w_i
    ? write_en_icache
    : (v_i & ((&pc_r[0+:icache_block_offset_width_lp]) | ~read_pc_plus4_i));


  // Tag compare and way select: each way picks its word while its tag is
  // compared, and the first way that hits supplies the instruction.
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


  // synopsys translate_off
  initial begin
    assert (`BSG_IS_POW2(icache_ways_p))
      else $error("[BSG_ERROR][ICACHE] icache_ways_p (%0d) must be a power of 2.", icache_ways_p);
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
  // synopsys translate_on

endmodule

`BSG_ABSTRACT_MODULE(icache)
