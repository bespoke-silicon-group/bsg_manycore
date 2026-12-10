// Unit testbench for the vanilla core's icache (v/vanilla_bean/icache.sv). See README.md.
//
// It fetches like the core: sequential words within a block (no RAM read) and jumps to
// random blocks, back to back, honoring lru_stall_o; on a miss it refills the block and
// fetches the PC again. A model of true LRU over the blocks of each set predicts every
// hit and miss, and every instruction is checked. The blocks come from a pool a few
// times larger than the cache, so sets keep conflicting.
//
// Parameters (-G): icache_ways_p, icache_entries_p, icache_block_size_in_words_p.
// Plusargs: +seed=<n> (default 1), +cycles=<n> fetches (default 200000),
//           +pool=<n> blocks in the pool (default 3 x the blocks in the cache).

`include "bsg_vanilla_defines.svh"

module icache_tb;
  import bsg_vanilla_pkg::*;

  parameter icache_ways_p = 2;
  parameter icache_entries_p = 64;
  parameter icache_block_size_in_words_p = 4;
  // a 22-bit PC, as on the machines
  localparam icache_tag_width_lp = 22 - `BSG_SAFE_CLOG2(icache_entries_p);
  localparam pc_width_lp = 22;
  localparam lg_block_lp = `BSG_SAFE_CLOG2(icache_block_size_in_words_p);
  localparam sets_lp = icache_entries_p / icache_block_size_in_words_p / icache_ways_p;
  localparam lg_sets_lp = `BSG_SAFE_CLOG2(sets_lp);

  bit clk = 0;
  always #5 clk = ~clk;

  logic reset, network_reset;
  logic v, w, refill, read_pc_plus4;
  logic [pc_width_lp-1:0] pc_n, w_pc;
  logic [RV32_instr_width_gp-1:0] w_instr;
  logic [RV32_instr_width_gp-1:0] instr;
  logic [pc_width_lp-1:0] pc_r;
  logic miss, lru_stall, lru_busy;

  icache #(
    .icache_tag_width_p(icache_tag_width_lp)
    ,.icache_entries_p(icache_entries_p)
    ,.icache_block_size_in_words_p(icache_block_size_in_words_p)
    ,.icache_ways_p(icache_ways_p)
  ) dut (
    .clk_i(clk)
    ,.network_reset_i(network_reset)
    ,.reset_i(reset)
    ,.v_i(v)
    ,.w_i(w)
    ,.flush_i(1'b0)
    ,.read_pc_plus4_i(read_pc_plus4)
    ,.lru_stall_o(lru_stall)
    ,.lru_busy_o(lru_busy)
    ,.w_pc_i(w_pc)
    ,.w_instr_i(w_instr)
    ,.w_refill_i(refill)
    ,.pc_i(pc_n)
    ,.jalr_prediction_i('0)
    ,.instr_o(instr)
    ,.pred_or_jump_addr_o()
    ,.pc_r_o(pc_r)
    ,.icache_miss_o(miss)
    ,.icache_flush_r_o()
    ,.branch_predicted_taken_o()
  );

  // The word at a PC: an ADDI whose fields hold the PC, which the icache stores unchanged.
  function automatic logic [31:0] word(input logic [pc_width_lp-1:0] pc);
    logic [31:0] p;
    p = 32'(pc);
    return {p[11:0], p[16:12], 3'b000, p[21:17], 7'b0010011};
  endfunction

  // the model: for each set, its blocks from most to least recently used
  typedef logic [pc_width_lp-lg_block_lp-1:0] block_t;
  block_t order [sets_lp][$];

  function automatic int unsigned set_of(input block_t b);
    return int'(b) % sets_lp;
  endfunction

  function automatic bit model_has(input block_t b);
    foreach (order[set_of(b)][i]) if (order[set_of(b)][i] == b) return 1;
    return 0;
  endfunction

  // a use of b: it becomes the most recent; a block that is not there replaces the least recent
  function automatic void model_use(input block_t b);
    int unsigned s = set_of(b);
    foreach (order[s][i]) if (order[s][i] == b) begin order[s].delete(i); break; end
    if (order[s].size() == icache_ways_p) void'(order[s].pop_back());
    order[s].push_front(b);
  endfunction

  int unsigned seed = 1, cycles = 200000, pool;
  longint unsigned n_hits = 0, n_misses = 0, n_seq = 0, n_lru_w = 0, n_stalls = 0, n_fwd = 0, errors = 0;
  block_t pool_blocks [];

  task automatic tick;
    @(posedge clk); #1;
  endtask

  // one fetch; returns once the PC is in pc_r
  task automatic fetch(input logic [pc_width_lp-1:0] pc, input bit seq);
    v = 1'b1; w = 1'b0; refill = 1'b0;
    pc_n = pc;
    read_pc_plus4 = seq;
    #1;
    while (lru_stall) begin
      // the core stalls while the LRU order queue is full
      n_stalls++;
      v = 1'b0;
      tick();
      v = 1'b1;
      #1;
    end
    tick();
    v = 1'b0;
  endtask

  task automatic check_fetch(input logic [pc_width_lp-1:0] pc);
    block_t b = pc[pc_width_lp-1:lg_block_lp];
    bit expect_hit = model_has(b);
    if (pc_r !== pc) begin
      $error("pc_r=%h, expected %h", pc_r, pc); errors++;
    end
    if (miss !== !expect_hit) begin
      $error("pc=%h (set %0d): %s, the LRU model says %s", pc, set_of(b), miss ? "miss" : "hit", expect_hit ? "hit" : "miss");
      errors++;
    end
    if (!miss && instr !== word(pc)) begin
      $error("pc=%h: instruction %h, expected %h", pc, instr, word(pc)); errors++;
    end
  endtask

  task automatic refill_block(input logic [pc_width_lp-1:0] pc);
    repeat ($urandom_range(2, 0)) tick();
    for (int k = 0; k < icache_block_size_in_words_p; k++) begin
      // no writes while the icache writes an LRU order (in the core, a refill comes later)
      while (lru_busy) tick();
      v = 1'b1; w = 1'b1; refill = 1'b1;
      w_pc = {pc[pc_width_lp-1:lg_block_lp], lg_block_lp'(k)};
      w_instr = word(w_pc);
      tick();
      v = 1'b0; w = 1'b0; refill = 1'b0;
    end
    v = 1'b0; w = 1'b0; refill = 1'b0;
  endtask

  initial begin
    logic [pc_width_lp-1:0] pc;
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("cycles=%d", cycles));
    pool = 3 * sets_lp * icache_ways_p;
    void'($value$plusargs("pool=%d", pool));
    void'($urandom(seed));
    pool_blocks = new [pool];
    foreach (pool_blocks[i]) pool_blocks[i] = block_t'($urandom());

    v = 0; w = 0; refill = 0; read_pc_plus4 = 0; pc_n = '0; w_pc = '0; w_instr = '0;
    reset = 1; network_reset = 1;
    repeat (3) tick();

    // the loader: every word below icache_entries_p, as nbf.py writes it
    network_reset = 0;
    for (int i = 0; i < icache_entries_p; i++) begin
      v = 1; w = 1; refill = 0;
      w_pc = pc_width_lp'(i);
      w_instr = word(w_pc);
      tick();
    end
    v = 0; w = 0;
    // a set holds its ways in order, way 0 most recent; way k holds the block whose low tag bits are k
    for (int s = 0; s < sets_lp; s++)
      for (int k = 0; k < icache_ways_p; k++)
        order[s].push_back(block_t'(k * sets_lp + s));
    tick();
    reset = 0;
    tick();

    pc = '0;
    for (int n = 0; n < cycles; n++) begin
      bit seq;
      // a sequential fetch within the block (no RAM read) or a jump to a random block;
      // the first fetch is a jump, as the RAM outputs hold nothing yet
      seq = (n > 0) && (pc[0+:lg_block_lp] != '1) && ($urandom_range(2, 0) == 0);
      if (seq) begin
        pc = pc + 1'b1;
        n_seq++;
      end
      else begin
        pc = {pool_blocks[$urandom_range(pool-1, 0)], lg_block_lp'($urandom_range(icache_block_size_in_words_p-1, 0))};
      end
      fetch(pc, seq);
      check_fetch(pc);
      if (!seq) begin
        if (miss) begin
          n_misses++;
          refill_block(pc);
          model_use(pc[pc_width_lp-1:lg_block_lp]);
          fetch(pc, 1'b0);
          check_fetch(pc);
          n_hits++;
        end
        else begin
          n_hits++;
          model_use(pc[pc_width_lp-1:lg_block_lp]);
        end
      end
      if (errors > 10) break;
    end

    $display("icache_tb ways=%0d entries=%0d block=%0d sets=%0d pool=%0d seed=%0d: %0d fetches, %0d sequential, %0d hits, %0d misses, %0d LRU order writes, %0d stall cycles, %0d forwarded orders",
      icache_ways_p, icache_entries_p, icache_block_size_in_words_p, sets_lp, pool, seed,
      cycles, n_seq, n_hits, n_misses, n_lru_w, n_stalls, n_fwd);
    if (errors == 0) $display("PASS");
    else $display("FAIL: %0d errors", errors);
    $finish;
  end

  // coverage counts
  if (icache_ways_p > 1) begin: cov
    always @(posedge clk) begin
      if (!reset && dut.sa.q_pop) n_lru_w++;
      if (!reset && dut.sa.read_r && |(dut.sa.q_v_r & {dut.sa.q_addr_r[1] == dut.sa.read_addr, dut.sa.q_addr_r[0] == dut.sa.read_addr})) n_fwd++;
    end
  end
endmodule
