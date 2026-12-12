// Single-tile testbench.
// DUT: one bsg_manycore_tile_compute (2D mesh, ruche_factor_X_p = 0). The testbench is the rest of the machine: a host
// that loads and starts the tile, and a memory model that answers the tile's remote requests.
// The timing of everything the tile sees can be varied (plusargs below), which the same
// program must not notice. Modules bound into the core print traces, check end-of-run
// invariants and count events. See README.md.
//
// plusargs:
//   +prog=<hex>         instruction words, one per line (word 0 at PC 0)
//   +icache_words=<n>   load only the first n words into the icache (default: all); +nopad: no block padding
//   +icwin              load the icache through the window (stores to EPA 0x2000 + PC), as a tile can
//   +pc_init=<n>        pc_init_val CSR (word address), default: not written (0)
//   +dmem=<hex>         preload DMEM words 0.. through host stores
//   +dram=<hex>         preload the memory model at EVA +dram_base (default 81000000)
//   +prog2=<hex>        second code image, memory model only, at byte address +prog2_base=<hex>
//   +lat=<n>            base response latency (default 4)
//   +jitter=<n>         extra random latency 0..n per request
//   +reorder            deliver ready responses in random order (ifetch words of one request stay ordered)
//   +burst=<n>          hold responses until n are ready (or 60 cycles), then deliver back to back
//   +bp_fwd=<pct>       per-cycle probability (%) that the network does not accept a request from the tile
//   +bp_rev=<pct>       same for the tile's responses to host requests
//   +hold_rsp=<n>       hold all responses until n cycles after unfreeze
//   +events=<file>      lines "<cycle> <kind> <a> <b>" (hex a,b): kind 0 = host store epa=a data=b, 1 = host load epa=a
//   +readback           read back every icache word the host loaded, before the unfreeze
//   +seed=<n>           testbench random seed
//   +max_cycles=<n>     timeout after unfreeze (default 200000)
//   +trace              print EXE/WB/IRQ trace;  +verbose  print every request
`include "bsg_manycore_defines.svh"

module tile_tb
  import bsg_noc_pkg::*;
  import bsg_manycore_pkg::*;
 #(parameter num_tiles_x_p = 16
  ,parameter num_tiles_y_p = 8
  ,parameter icache_block_size_in_words_p = 4
  ,parameter dmem_size_p = 1024
  ,parameter icache_entries_p = 1024
  ,parameter icache_tag_width_p = 12
  ,parameter icache_ways_p = 1
  ,parameter vcache_block_size_in_words_p = 8
  ,parameter vcache_sets_p = 64
  ,parameter vcache_ways_p = 4
  ,parameter ipoly_hashing_p = 0
  ,parameter x_cord_width_p = 7
  ,parameter y_cord_width_p = 7
  ,parameter addr_width_p = 28
  ,parameter data_width_p = 32
  ,parameter tile_mx_p = 1
  ,parameter tile_my_p = 1
  );

  localparam x_sub_lp = `BSG_SAFE_CLOG2(num_tiles_x_p);
  localparam y_sub_lp = `BSG_SAFE_CLOG2(num_tiles_y_p);
  localparam pod_x_cord_width_lp = x_cord_width_p - x_sub_lp;
  localparam pod_y_cord_width_lp = y_cord_width_p - y_sub_lp;
  localparam pc_width_lp = icache_tag_width_p + `BSG_SAFE_CLOG2(icache_entries_p);
  localparam lg_iblk_lp = `BSG_SAFE_CLOG2(icache_block_size_in_words_p);

  wire [x_cord_width_p-1:0] my_gx = {pod_x_cord_width_lp'(1), x_sub_lp'(tile_mx_p)};
  wire [y_cord_width_p-1:0] my_gy = {pod_y_cord_width_lp'(1), y_sub_lp'(tile_my_p)};
  wire [x_cord_width_p-1:0] host_x = {pod_x_cord_width_lp'(1), x_sub_lp'(0)};
  wire [y_cord_width_p-1:0] host_y = '0;

  `declare_bsg_manycore_packet_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  `declare_bsg_manycore_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);

  bit clk = 0;
  always #5 clk = ~clk;
  logic reset = 1;

  // The testbench plays the tile's neighbors on whole packets (link_li, link_lo). A request
  // on the tile's links leaves out one coordinate (bsg_manycore_defines.svh): src_y on W/E,
  // which the testbench restores with the tile's y, as it is in the tile's row; x_cord on
  // N/S, restored with the tile's x, as it is in the tile's column. A response on W/E
  // leaves out y_cord, also restored with the tile's y, as it is in its destination row.
  `declare_bsg_ready_and_link_sif_s(`bsg_manycore_packet_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p), tb_fwd_link_s);
  typedef struct packed {
    tb_fwd_link_s fwd;
    bsg_manycore_rev_link_sif_s rev;
  } tb_link_s;
  tb_link_s [S:W] link_li, link_lo;

`ifdef bsg_manycore_row_link_fwd_pack
`ifdef bsg_manycore_row_link_rev_pack
  `declare_bsg_manycore_row_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  bsg_manycore_row_link_sif_s [E:W] tile_hor_link_li, tile_hor_link_lo;
`else
  // a revision whose W/E links are bsg_manycore_link_sif_s, with whole responses
  bsg_manycore_link_sif_s [E:W] tile_hor_link_li, tile_hor_link_lo;
`endif
  bsg_manycore_link_sif_s [S:N] tile_ver_link_li, tile_ver_link_lo;

  for (genvar d = W; d <= E; d++) begin: row
    assign tile_hor_link_li[d].fwd.v = link_li[d].fwd.v;
    assign tile_hor_link_li[d].fwd.ready_and_rev = link_li[d].fwd.ready_and_rev;
    assign tile_hor_link_li[d].fwd.data =
      `bsg_manycore_row_link_fwd_pack(link_li[d].fwd.data, x_cord_width_p, y_cord_width_p);
    assign link_lo[d].fwd.v = tile_hor_link_lo[d].fwd.v;
    assign link_lo[d].fwd.ready_and_rev = tile_hor_link_lo[d].fwd.ready_and_rev;
    assign link_lo[d].fwd.data =
      `bsg_manycore_row_link_fwd_unpack(tile_hor_link_lo[d].fwd.data, my_gy, x_cord_width_p, y_cord_width_p);

    assign tile_hor_link_li[d].rev.v = link_li[d].rev.v;
    assign tile_hor_link_li[d].rev.ready_and_rev = link_li[d].rev.ready_and_rev;
    assign link_lo[d].rev.v = tile_hor_link_lo[d].rev.v;
    assign link_lo[d].rev.ready_and_rev = tile_hor_link_lo[d].rev.ready_and_rev;
`ifdef bsg_manycore_row_link_rev_pack
    assign tile_hor_link_li[d].rev.data =
      `bsg_manycore_row_link_rev_pack(link_li[d].rev.data, x_cord_width_p, y_cord_width_p);
    assign link_lo[d].rev.data =
      `bsg_manycore_row_link_rev_unpack(tile_hor_link_lo[d].rev.data, my_gy, x_cord_width_p, y_cord_width_p);
`else
    assign tile_hor_link_li[d].rev.data = link_li[d].rev.data;
    assign link_lo[d].rev.data = tile_hor_link_lo[d].rev.data;
`endif
  end

  for (genvar d = N; d <= S; d++) begin: col
    assign tile_ver_link_li[d].fwd.v = link_li[d].fwd.v;
    assign tile_ver_link_li[d].fwd.ready_and_rev = link_li[d].fwd.ready_and_rev;
    assign tile_ver_link_li[d].fwd.data =
      `bsg_manycore_col_link_fwd_pack(link_li[d].fwd.data, x_cord_width_p, y_cord_width_p);
    assign tile_ver_link_li[d].rev = link_li[d].rev;
    assign link_lo[d].fwd.v = tile_ver_link_lo[d].fwd.v;
    assign link_lo[d].fwd.ready_and_rev = tile_ver_link_lo[d].fwd.ready_and_rev;
    assign link_lo[d].fwd.data =
      `bsg_manycore_col_link_fwd_unpack(tile_ver_link_lo[d].fwd.data, my_gx, x_cord_width_p, y_cord_width_p);
    assign link_lo[d].rev = tile_ver_link_lo[d].rev;
  end

  bsg_manycore_tile_compute #(
    .dmem_size_p(dmem_size_p)
    ,.vcache_size_p(vcache_sets_p*vcache_ways_p*vcache_block_size_in_words_p)
    ,.icache_entries_p(icache_entries_p)
    ,.icache_tag_width_p(icache_tag_width_p)
    ,.icache_block_size_in_words_p(icache_block_size_in_words_p)
    ,.icache_ways_p(icache_ways_p)
    ,.x_cord_width_p(x_cord_width_p)
    ,.y_cord_width_p(y_cord_width_p)
    ,.pod_x_cord_width_p(pod_x_cord_width_lp)
    ,.pod_y_cord_width_p(pod_y_cord_width_lp)
    ,.num_tiles_x_p(num_tiles_x_p)
    ,.num_tiles_y_p(num_tiles_y_p)
    ,.data_width_p(data_width_p)
    ,.addr_width_p(addr_width_p)
    ,.num_vcache_rows_p(1)
    ,.vcache_block_size_in_words_p(vcache_block_size_in_words_p)
    ,.vcache_sets_p(vcache_sets_p)
    ,.ipoly_hashing_p(ipoly_hashing_p)
    ,.ruche_factor_X_p(0)
    ,.ruche_factor_Y_p(0)
    ,.barrier_ruche_factor_X_p(3)
    ,.barrier_ruche_factor_Y_p(0)
  ) dut (
    .clk_i(clk)
    ,.reset_i(reset)
    ,.reset_o()
    ,.ver_link_i(tile_ver_link_li)
    ,.ver_link_o(tile_ver_link_lo)
    ,.hor_link_i(tile_hor_link_li)
    ,.hor_link_o(tile_hor_link_lo)
    ,.ver_barrier_link_i('0)
    ,.ver_barrier_link_o()
    ,.hor_barrier_link_i('0)
    ,.hor_barrier_link_o()
    ,.global_x_i(my_gx)
    ,.global_y_i(my_gy)
    ,.global_x_o()
    ,.global_y_o()
  );
`else
  // The RTL of a revision before the reduced links and the single compute tile (REF=<rev>
  // in the Makefile): its links carry whole packets, and its 2D mesh tile is
  // bsg_manycore_tile_compute_mesh.
  bsg_manycore_tile_compute_mesh #(
    .dmem_size_p(dmem_size_p)
    ,.vcache_size_p(vcache_sets_p*vcache_ways_p*vcache_block_size_in_words_p)
    ,.icache_entries_p(icache_entries_p)
    ,.icache_tag_width_p(icache_tag_width_p)
    ,.icache_block_size_in_words_p(icache_block_size_in_words_p)
    ,.icache_ways_p(icache_ways_p)
    ,.x_cord_width_p(x_cord_width_p)
    ,.y_cord_width_p(y_cord_width_p)
    ,.pod_x_cord_width_p(pod_x_cord_width_lp)
    ,.pod_y_cord_width_p(pod_y_cord_width_lp)
    ,.num_tiles_x_p(num_tiles_x_p)
    ,.num_tiles_y_p(num_tiles_y_p)
    ,.data_width_p(data_width_p)
    ,.addr_width_p(addr_width_p)
    ,.vcache_block_size_in_words_p(vcache_block_size_in_words_p)
    ,.vcache_sets_p(vcache_sets_p)
    ,.ipoly_hashing_p(ipoly_hashing_p)
  ) dut (
    .clk_i(clk)
    ,.reset_i(reset)
    ,.reset_o()
    ,.link_i(link_li)
    ,.link_o(link_lo)
    ,.barrier_link_i('0)
    ,.barrier_link_o()
    ,.barrier_ruche_link_i('0)
    ,.barrier_ruche_link_o()
    ,.global_x_i(my_gx)
    ,.global_y_i(my_gy)
    ,.global_x_o()
    ,.global_y_o()
  );
`endif

  // EVA -> NPA for preloading the memory model with the same map the core uses
  logic [31:0] xl_eva;
  logic [x_cord_width_p-1:0] xl_x;
  logic [y_cord_width_p-1:0] xl_y;
  logic [addr_width_p-1:0] xl_epa;
  bsg_manycore_eva_to_npa #(
    .data_width_p(data_width_p), .addr_width_p(addr_width_p)
    ,.x_cord_width_p(x_cord_width_p), .y_cord_width_p(y_cord_width_p)
    ,.pod_x_cord_width_p(pod_x_cord_width_lp), .pod_y_cord_width_p(pod_y_cord_width_lp)
    ,.num_tiles_x_p(num_tiles_x_p), .num_tiles_y_p(num_tiles_y_p)
    ,.num_vcache_rows_p(1)
    ,.vcache_block_size_in_words_p(vcache_block_size_in_words_p)
    ,.vcache_size_p(vcache_sets_p*vcache_ways_p*vcache_block_size_in_words_p)
    ,.vcache_sets_p(vcache_sets_p), .ipoly_hashing_p(ipoly_hashing_p)
  ) xl (
    .eva_i(xl_eva), .tgo_x_i('0), .tgo_y_i('0)
    ,.pod_x_i(pod_x_cord_width_lp'(1)), .pod_y_i(pod_y_cord_width_lp'(1))
    ,.x_cord_o(xl_x), .y_cord_o(xl_y), .epa_o(xl_epa), .is_invalid_addr_o()
  );

  // ---------------- random ----------------
  longint unsigned rng = 64'h9E3779B97F4A7C15;
  function automatic int unsigned rnd();
    rng = rng ^ (rng << 13);
    rng = rng ^ (rng >> 7);
    rng = rng ^ (rng << 17);
    return rng[47:16];
  endfunction
  function automatic int unsigned rnd_n(input int unsigned n);
    return (n == 0) ? 0 : (rnd() % n);
  endfunction

  // ---------------- memory model ----------------
  logic [31:0] mem [longint];
  function automatic longint mkey(input [y_cord_width_p-1:0] y, input [x_cord_width_p-1:0] x, input [addr_width_p-1:0] a);
    return {y, x, a};
  endfunction
  function automatic logic [31:0] mrd(input longint k);
    return mem.exists(k) ? mem[k] : 32'h0;
  endfunction

  // ---------------- queues ----------------
  bsg_manycore_packet_s host_q [$];           // TB -> tile requests (N link, fwd)
  bsg_manycore_return_packet_s pend_pkt [$];  // responses waiting for delivery
  longint pend_t [$];
  int pend_grp [$];
  int grp_ctr = 0;

  int lat = 4;
  int jitter = 0;
  int burst = 0;
  int bp_fwd = 0;
  int bp_rev = 0;
  int max_cycles = 200000;
  int hold_rsp = 0;
  bit reorder = 0;
  bit trace = 0;
  bit verbose = 0;
  longint cyc = 0;
  longint t_unfreeze = -1;
  int host_rsp_cnt = 0;
  int host_req_cnt = 0;

  // Host loads of the icache. The icache returns the word at a PC as it was written, with
  // bits [1:0] = 2'b11, or 0 if it holds another block there. Through the window it returns
  // the word in a slot (the PC bits below the tag), or the PC of that word. A load must return
  // what the icache can have been given: by the host, or by a refill from the code images
  // (a load at a PC may also return 0). A readback before the unfreeze must return exactly
  // what was loaded. The tile answers the host in order, so each response pairs with the
  // oldest request.
  localparam lg_ic_entries_lp = `BSG_SAFE_CLOG2(icache_entries_p);
  localparam ic_window_lp = 'h2000;
  typedef enum int {e_ic_none, e_ic_pc, e_ic_exact, e_ic_slot, e_ic_slot_pc} ic_load_e;
  logic [31:0] ic_words [longint][$];         // pc -> the words the icache can hold for it
  logic [31:0] ic_slot_pcs [longint][$];      // slot -> the PCs whose words it can hold
  ic_load_e host_ic_kind [$];                 // per host request
  logic [31:0] host_ic_a [$];                 // its PC or slot
  logic [31:0] host_ic_exp [$];
  int ic_loads = 0;
  function automatic ic_load_e ic_load_kind(input [addr_width_p-1:0] epa);
    if (epa[pc_width_lp] && (epa >> (pc_width_lp + 1)) == 0) return e_ic_pc;
    if ((epa >> (lg_ic_entries_lp + 1)) == (ic_window_lp >> (lg_ic_entries_lp + 1)))
      return epa[lg_ic_entries_lp] ? e_ic_slot_pc : e_ic_slot;
    return e_ic_none;
  endfunction
  // A slot is the way (with more than one), the set and the offset, from the top bit down: a
  // network write of PC p puts it in slot p % entries, and a refill in any way of its set.
  function automatic void ic_may_hold(input logic [31:0] pc, input logic [31:0] w);
    longint slot;
    bit seen;
    ic_words[pc].push_back(w | 32'h3);
    for (int k = 0; k < icache_ways_p; k++) begin
      slot = pc % (icache_entries_p / icache_ways_p) + k * (icache_entries_p / icache_ways_p);
      seen = 0;
      foreach (ic_slot_pcs[slot][i]) if (ic_slot_pcs[slot][i] == pc) seen = 1;
      if (!seen) ic_slot_pcs[slot].push_back(pc);
    end
  endfunction
  function automatic bit ic_holds(input logic [31:0] pc, input logic [31:0] w);
    if (ic_words.exists(pc)) foreach (ic_words[pc][i]) if (w === ic_words[pc][i]) return 1;
    return 0;
  endfunction
  final if ($test$plusargs("cov")) $display("[ICREAD] %0d icache loads checked", ic_loads);

  // events
  longint ev_t [$];
  int ev_kind [$];
  logic [31:0] ev_a [$];
  logic [31:0] ev_b [$];

  // inbound drivers (registered)
  logic hv_r = 0, rv_r = 0;
  bsg_manycore_packet_s hd_r;
  bsg_manycore_return_packet_s rd_r;
  logic [S:W] fwd_rdy_r = '1, rev_rdy_r = '1;
  always_comb begin
    link_li = '0;
    for (int d = W; d <= S; d++) begin
      link_li[d].fwd.ready_and_rev = fwd_rdy_r[d];
      link_li[d].rev.ready_and_rev = rev_rdy_r[d];
    end
    link_li[N].fwd.v    = hv_r;
    link_li[N].fwd.data = hd_r;
    link_li[N].rev.v    = rv_r;
    link_li[N].rev.data = rd_r;
  end

  function automatic logic [31:0] pack_load(input bsg_manycore_load_info_s li, input logic [31:0] w);
    logic [7:0] b; logic [15:0] h;
    b = w[8*li.part_sel +: 8];
    h = w[16*li.part_sel[1] +: 16];
    if (li.is_byte_op) return {{24{~li.is_unsigned_op & b[7]}}, b};
    if (li.is_hex_op)  return {{16{~li.is_unsigned_op & h[15]}}, h};
    return w;
  endfunction

  task automatic push_rsp(input bsg_manycore_return_packet_s r, input longint t, input int g);
    pend_pkt.push_back(r);
    pend_t.push_back(t);
    pend_grp.push_back(g);
  endtask

  // apply the request to the memory model now (request order), deliver the response later
  task automatic respond(input bsg_manycore_packet_s p);
    bsg_manycore_return_packet_s r;
    longint k, t;
    logic [31:0] old, nw;
    k = mkey(p.y_cord, p.x_cord, p.addr);
    t = cyc + lat + rnd_n(jitter + 1);
    grp_ctr++;
    r.y_cord = p.src_y_cord;
    r.x_cord = p.src_x_cord;
    r.reg_id = p.reg_id;
    r.data = '0;
    r.pkt_type = e_return_credit;
    old = mrd(k);
    case (p.op_v2)
      e_remote_load: begin
        if (p.payload.load_info_s.load_info.icache_fetch) begin
          for (int i = 0; i < icache_block_size_in_words_p; i++) begin
            longint kk;
            kk = mkey(p.y_cord, p.x_cord, {p.addr[addr_width_p-1:lg_iblk_lp], lg_iblk_lp'(i)});
            r.pkt_type = e_return_ifetch;
            r.data = mrd(kk);
            push_rsp(r, t + rnd_n(jitter + 1) * i, grp_ctr);
          end
          return;
        end
        r.pkt_type = p.payload.load_info_s.load_info.float_wb ? e_return_float_wb : e_return_int_wb;
        r.data = pack_load(p.payload.load_info_s.load_info, old);
      end
      e_remote_store: begin
        nw = old;
        for (int i = 0; i < 4; i++) if (p.reg_id.store_mask_s.mask[i]) nw[8*i+:8] = p.payload[8*i+:8];
        mem[k] = nw;
        r.reg_id = '0;
      end
      e_remote_sw: mem[k] = p.payload;
      e_remote_amoswap: begin mem[k] = p.payload;       r.pkt_type = e_return_int_wb; r.data = old; end
      e_remote_amoor:   begin mem[k] = old | p.payload; r.pkt_type = e_return_int_wb; r.data = old; end
      e_remote_amoadd:  begin mem[k] = old + p.payload; r.pkt_type = e_return_int_wb; r.data = old; end
      default: $display("[TB] unexpected op %0d", p.op_v2);
    endcase
    push_rsp(r, t, grp_ctr);
  endtask

  // pick the index of the next response to deliver, or -1
  bit burst_open = 0;
  longint burst_wait = 0;
  function automatic int pick_rsp();
    int cand [$];
    int nready;
    if (pend_pkt.size() == 0) return -1;
    if (t_unfreeze >= 0 && cyc - t_unfreeze < hold_rsp) return -1;
    if (!reorder) begin
      if (pend_t[0] > cyc) return -1;
      cand.push_back(0);
    end
    else begin
      for (int i = 0; i < pend_pkt.size(); i++) begin
        bit blocked;
        blocked = 0;
        if (pend_t[i] > cyc) blocked = 1;
        for (int j = 0; j < i; j++) if (pend_grp[j] == pend_grp[i]) blocked = 1;
        if (!blocked) cand.push_back(i);
      end
      if (cand.size() == 0) return -1;
    end
    if (burst > 0) begin
      nready = 0;
      for (int i = 0; i < pend_pkt.size(); i++) if (pend_t[i] <= cyc) nready++;
      if (!burst_open) begin
        if (nready >= burst || burst_wait > 60) burst_open = 1;
        else begin burst_wait++; return -1; end
      end
    end
    return cand[rnd_n(cand.size())];
  endfunction

  // ---------------- main clocked process ----------------
  bit finished = 0;
  bit settled = 0;
  int fin_cnt = 0;
  always @(posedge clk) begin
    cyc <= cyc + 1;
    // back-pressure for the next cycle
    for (int d = W; d <= S; d++) begin
      fwd_rdy_r[d] <= (rnd_n(100) >= bp_fwd);
      rev_rdy_r[d] <= (rnd_n(100) >= bp_rev);
    end
    // scheduled host events
    while (t_unfreeze >= 0 && ev_t.size() != 0 && ev_t[0] <= cyc - t_unfreeze) begin
      if (ev_kind[0] == 0) host_store(ev_a[0][addr_width_p-1:0], ev_b[0]);
      else                 host_load(ev_a[0][addr_width_p-1:0]);
      void'(ev_t.pop_front()); void'(ev_kind.pop_front()); void'(ev_a.pop_front()); void'(ev_b.pop_front());
    end
    // inbound drivers
    if (!hv_r || link_lo[N].fwd.ready_and_rev) begin
      if (host_q.size() != 0) begin hv_r <= 1'b1; hd_r <= host_q.pop_front(); end
      else hv_r <= 1'b0;
    end
    if (!rv_r || link_lo[N].rev.ready_and_rev) begin
      int idx;
      idx = pick_rsp();
      if (idx >= 0) begin
        rv_r <= 1'b1; rd_r <= pend_pkt[idx];
        if (verbose) $display("[RET] c=%0d type=%0d reg_id=%h data=%h", cyc - t_unfreeze + 1, pend_pkt[idx].pkt_type, pend_pkt[idx].reg_id, pend_pkt[idx].data);
        pend_pkt.delete(idx); pend_t.delete(idx); pend_grp.delete(idx);
      end
      else begin
        rv_r <= 1'b0;
        if (pend_pkt.size() == 0 || burst_open) begin burst_open = 0; burst_wait = 0; end
      end
    end
    // outbound captures
    for (int d = W; d <= S; d++) if (settled) begin
      if (link_lo[d].fwd.v & fwd_rdy_r[d]) begin
        bsg_manycore_packet_s p;
        p = link_lo[d].fwd.data;
        if (verbose)
          $display("[REQ] c=%0d dir=%0d op=%0d dst(y,x)=(%0d,%0d) epa=%h reg_id=%h payload=%h",
                   cyc - t_unfreeze, d, p.op_v2, p.y_cord, p.x_cord, p.addr, p.reg_id, p.payload);
        if (p.y_cord == host_y && (p.op_v2 == e_remote_store || p.op_v2 == e_remote_sw)) begin
          $display("[HOST] epa=%h data=%h", p.addr, p.payload);
          if (p.addr == 'h3ab4) begin $display("[FINISH] data=%h c=%0d", p.payload, cyc - t_unfreeze); finished <= 1; end
          if (p.addr == 'h3ab6) begin $display("[FAILCALL] data=%h", p.payload); finished <= 1; end
        end
        respond(p);
      end
      if (link_lo[d].rev.v & rev_rdy_r[d]) begin
        bsg_manycore_return_packet_s r;
        r = link_lo[d].rev.data;
        host_rsp_cnt <= host_rsp_cnt + 1;
        if (trace) $display("[HRSP] c=%0d type=%0d data=%h", cyc - t_unfreeze, r.pkt_type, r.data);
        if (host_ic_kind.size() == 0) $display("[ICREAD] error: a response to no request");
        else begin
          ic_load_e kind;
          logic [31:0] a, exp;
          bit ok;
          kind = host_ic_kind.pop_front(); a = host_ic_a.pop_front(); exp = host_ic_exp.pop_front();
          ok = 1;
          case (kind)
            e_ic_exact: ok = (r.data === exp);
            e_ic_pc:    ok = (r.data === '0) || !ic_words.exists(a) || ic_holds(a, r.data);
            e_ic_slot:  if (ic_slot_pcs.exists(a)) begin
                          ok = 0;
                          foreach (ic_slot_pcs[a][i]) if (ic_holds(ic_slot_pcs[a][i], r.data)) ok = 1;
                        end
            e_ic_slot_pc: if (ic_slot_pcs.exists(a)) begin
                          ok = 0;
                          foreach (ic_slot_pcs[a][i]) if (r.data === {ic_slot_pcs[a][i][29:0], 2'b00}) ok = 1;
                        end
            default: ;
          endcase
          if (!ok) $display("[ICREAD] error: kind %0d at %h returned %h (readback expects %h)", kind, a, r.data, exp);
          if (kind != e_ic_none) ic_loads <= ic_loads + 1;
        end
      end
    end
    if (finished && pend_pkt.size() == 0 && !rv_r) begin
      fin_cnt <= fin_cnt + 1;
      if (fin_cnt == 400) $finish;   // long enough for the last credits under heavy back-pressure
    end
    if (t_unfreeze >= 0 && cyc - t_unfreeze > max_cycles) begin
      $display("[TIMEOUT] no finish after %0d cycles", max_cycles);
      $finish;
    end
  end

  // ---------------- host helpers ----------------
  task automatic host_store(input [addr_width_p-1:0] epa, input [31:0] data);
    bsg_manycore_packet_s p;
    p = '0;
    p.addr = epa;
    p.op_v2 = e_remote_sw;
    p.payload = data;
    p.src_y_cord = host_y;
    p.src_x_cord = host_x;
    p.y_cord = my_gy;
    p.x_cord = my_gx;
    host_q.push_back(p);
    host_req_cnt++;
    // a store through the window writes the word at PC = slot
    if (ic_load_kind(epa) == e_ic_pc) ic_may_hold(epa[0+:pc_width_lp], data);
    if (ic_load_kind(epa) == e_ic_slot) ic_may_hold(epa[0+:lg_ic_entries_lp], data);
    host_ic_kind.push_back(e_ic_none); host_ic_a.push_back('0); host_ic_exp.push_back('0);
  endtask

  task automatic host_load(input [addr_width_p-1:0] epa, input bit readback = 0, input logic [31:0] exp = '0);
    bsg_manycore_packet_s p;
    p = '0;
    p.addr = epa;
    p.op_v2 = e_remote_load;
    p.src_y_cord = host_y;
    p.src_x_cord = host_x;
    p.y_cord = my_gy;
    p.x_cord = my_gx;
    host_q.push_back(p);
    host_req_cnt++;
    host_ic_kind.push_back(readback ? e_ic_exact : ic_load_kind(epa));
    host_ic_a.push_back((ic_load_kind(epa) == e_ic_pc) ? 32'(epa[0+:pc_width_lp]) : 32'(epa[0+:lg_ic_entries_lp]));
    host_ic_exp.push_back(exp);
  endtask

  // The test sequence runs on the falling edge: it reads what the clocked process left and
  // queues the next phase before that process runs again, the same way in every simulator.
  task automatic wait_host_idle();
    @(negedge clk);
    while (host_q.size() != 0 || hv_r || host_rsp_cnt < host_req_cnt) @(negedge clk);
  endtask

  function automatic int read_hex(input string fn, ref logic [31:0] a [0:65535]);
    int fd, r, n;
    logic [31:0] w;
    n = 0;
    fd = $fopen(fn, "r");
    if (fd == 0) begin $display("[TB] cannot open %s", fn); $finish; end
    while (!$feof(fd)) begin
      r = $fscanf(fd, "%h\n", w);
      if (r == 1) begin a[n] = w; n++; end
      else break;
    end
    $fclose(fd);
    return n;
  endfunction

  // ---------------- test sequence ----------------
  logic [31:0] prog [0:65535];
  logic [31:0] dmem_img [0:65535];
  logic [31:0] dram_img [0:65535];
  int nprog = 0, ndmem = 0, ndram = 0;
  string fn;
  int icache_words = -1;
  int nload;
  int pc_init = -1;
  int seed = 1;
  logic [31:0] dram_base = 32'h8100_0000;
  logic [31:0] prog2 [0:65535];
  int nprog2 = 0;
  logic [31:0] prog2_base = 32'h0;   // byte address of the second code image

  initial begin
    void'($value$plusargs("lat=%d", lat));
    void'($value$plusargs("jitter=%d", jitter));
    void'($value$plusargs("burst=%d", burst));
    void'($value$plusargs("bp_fwd=%d", bp_fwd));
    void'($value$plusargs("bp_rev=%d", bp_rev));
    void'($value$plusargs("max_cycles=%d", max_cycles));
    void'($value$plusargs("hold_rsp=%d", hold_rsp));
    void'($value$plusargs("icache_words=%d", icache_words));
    void'($value$plusargs("pc_init=%d", pc_init));
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("dram_base=%h", dram_base));
    reorder = $test$plusargs("reorder");
    trace = $test$plusargs("trace");
    verbose = $test$plusargs("verbose");
    rng = 64'h9E3779B97F4A7C15 ^ (longint'(seed) * 64'h2545F4914F6CDD1D);
    repeat (8) void'(rnd());
    if ($value$plusargs("prog=%s", fn)) nprog = read_hex(fn, prog);
    if ($value$plusargs("dmem=%s", fn)) ndmem = read_hex(fn, dmem_img);
    if ($value$plusargs("prog2=%s", fn)) nprog2 = read_hex(fn, prog2);
    void'($value$plusargs("prog2_base=%h", prog2_base));
    if ($value$plusargs("dram=%s", fn)) ndram = read_hex(fn, dram_img);
    if ($value$plusargs("events=%s", fn)) begin
      int fd, r, k;
      longint t;
      logic [31:0] a, b;
      fd = $fopen(fn, "r");
      if (fd == 0) begin $display("[TB] cannot open %s", fn); $finish; end
      while (!$feof(fd)) begin
        r = $fscanf(fd, "%d %d %h %h\n", t, k, a, b);
        if (r == 4) begin ev_t.push_back(t); ev_kind.push_back(k); ev_a.push_back(a); ev_b.push_back(b); end
        else break;
      end
      $fclose(fd);
    end

    repeat (10) @(negedge clk);
    settled = 1;
    repeat (10) @(negedge clk);
    reset = 0;
    repeat (10) @(negedge clk);

    // preload the memory model through the core's own EVA map, one word per clock: the
    // translation settles between two falling edges, and no step can end on a clock edge
    for (int i = 0; i < nprog; i++) begin
      xl_eva = 32'h8000_0000 + 4*i;
      @(negedge clk);
      mem[mkey(xl_y, xl_x, xl_epa)] = prog[i];
      ic_may_hold(i, prog[i]);
    end
    for (int i = 0; i < nprog2; i++) begin
      xl_eva = 32'h8000_0000 + prog2_base + 4*i;
      @(negedge clk);
      mem[mkey(xl_y, xl_x, xl_epa)] = prog2[i];
      ic_may_hold(prog2_base/4 + i, prog2[i]);
    end
    // a refill brings the whole last block of an image: the words past its end read 0
    for (int i = nprog; i % icache_block_size_in_words_p != 0; i++) ic_may_hold(i, 32'h0);
    for (int i = prog2_base/4 + nprog2; nprog2 != 0 && i % icache_block_size_in_words_p != 0; i++) ic_may_hold(i, 32'h0);
    for (int i = 0; i < ndram; i++) begin
      xl_eva = dram_base + 4*i;
      @(negedge clk);
      mem[mkey(xl_y, xl_x, xl_epa)] = dram_img[i];
    end
    @(negedge clk);

    // icache load
    // With more than one way, load every slot by default, as nbf.py does: there are no valid
    // bits, and a slot left at its initial value could duplicate a block in another way.
    nload = (icache_words >= 0) ? icache_words : ((icache_ways_p > 1) ? icache_entries_p : nprog);
    if (nload > icache_entries_p) nload = icache_entries_p;
    if (!$test$plusargs("nopad"))
      nload = ((nload + icache_block_size_in_words_p - 1) / icache_block_size_in_words_p) * icache_block_size_in_words_p;
    for (int i = 0; i < nload; i++)
      host_store($test$plusargs("icwin") ? (ic_window_lp | i) : ((1 << pc_width_lp) | i), (i < nprog) ? prog[i] : 32'h0000_0013);
    // Give every icache line that was not loaded a tag no test PC uses (0xfff), as a careful loader would.
    // (The icache has no valid bits; Verilator's zero-initialized tags would otherwise "hit" for tag 0.)
    if (icache_words >= 0 && !$test$plusargs("noinval"))
      for (int i = nload; i < icache_entries_p; i++)
        host_store((1 << pc_width_lp) | (((1 << icache_tag_width_p) - 1) << `BSG_SAFE_CLOG2(icache_entries_p)) | i, 32'h0);
    if ($test$plusargs("readback")) begin
      // by PC, and by slot through the window: the word and its PC
      for (int i = 0; i < nload; i++) begin
        host_load((1 << pc_width_lp) | i, 1, ((i < nprog) ? prog[i] : 32'h0000_0013) | 32'h3);
        host_load(ic_window_lp | i, 1, ((i < nprog) ? prog[i] : 32'h0000_0013) | 32'h3);
        host_load(ic_window_lp | icache_entries_p | i, 1, i << 2);
      end
      // the lines given another tag above: a miss by PC
      if (icache_words >= 0 && !$test$plusargs("noinval"))
        for (int i = nload; i < icache_entries_p; i++) begin
          host_load((1 << pc_width_lp) | i, 1, 32'h0);
          host_load(ic_window_lp | i, 1, 32'h3);
          host_load(ic_window_lp | icache_entries_p | i, 1, ((((1 << icache_tag_width_p) - 1) << lg_ic_entries_lp) | i) << 2);
        end
    end
    for (int i = 0; i < ndmem; i++)
      host_store(i, dmem_img[i]);
    if (pc_init >= 0) host_store('h8003, pc_init);
    wait_host_idle();

    // unfreeze
    host_store('h8000, 0);
    wait_host_idle();
    t_unfreeze = cyc;
  end

endmodule

// Trace bound into vanilla_core (enabled with +trace).
module tile_tb_trace
  (input clk_i, input reset_i
  ,input int_rf_wen, input [4:0] int_rf_waddr, input [31:0] int_rf_wdata
  ,input float_rf_wen, input [4:0] float_rf_waddr, input [32:0] float_rf_wdata
  ,input exe_valid, input stall_all, input stall_id, input flush, input [31:0] exe_pc_plus4, input [31:0] exe_instr
  ,input irq_entered, input mret_called, input [21:0] npc_r, input [21:0] mepc_r
  ,input int_force, input float_force);
  bit trace;
  longint c = 0;
  initial trace = $test$plusargs("trace");
  always @(posedge clk_i) if (!reset_i) c <= c + 1; else c <= 0;
  always @(negedge clk_i) if (trace && !reset_i) begin
    if (exe_valid && !stall_all) $display("[EXE] c=%0d pc=%h instr=%h", c, exe_pc_plus4 - 4, exe_instr);
    if (int_rf_wen && int_rf_waddr != 0) $display("[WB] c=%0d x%0d <= %h", c, int_rf_waddr, int_rf_wdata);
    if (float_rf_wen) $display("[FWB] c=%0d f%0d <= %h", c, float_rf_waddr, float_rf_wdata);
    if (irq_entered) $display("[IRQ] c=%0d mepc<=%h", c, {npc_r, 2'b00});
    if (mret_called) $display("[MRET] c=%0d to %h", c, {mepc_r, 2'b00});
    if (int_force) $display("[FORCE] c=%0d int", c);
    if (float_force) $display("[FORCE] c=%0d float", c);
  end
endmodule

bind vanilla_core tile_tb_trace tile_tb_trace_i
  (.clk_i(clk_i), .reset_i(reset_i)
  ,.int_rf_wen(int_rf_wen), .int_rf_waddr(int_rf_waddr), .int_rf_wdata(int_rf_wdata)
  ,.float_rf_wen(float_rf_wen), .float_rf_waddr(float_rf_waddr), .float_rf_wdata(float_rf_wdata)
  ,.exe_valid(exe_r.valid), .stall_all(stall_all), .stall_id(stall_id), .flush(flush)
  ,.exe_pc_plus4(exe_r.pc_plus4), .exe_instr(exe_r.instruction)
  ,.irq_entered(mcsr_interrupt_entered_li), .mret_called(mcsr_mret_called_li), .npc_r(npc_r), .mepc_r(mepc_r)
  ,.int_force(int_remote_load_resp_force_i), .float_force(float_remote_load_resp_force_i));

// fcsr activity trace (enabled with +trace)
module tile_tb_fcsr_trace
  (input clk_i, input reset_i, input v_i, input [2:0] funct3_i, input [4:0] rs1_i, input [7:0] data_i, input [11:0] addr_i
  ,input [1:0] fflags_v_i, input [1:0][4:0] fflags_i, input [4:0] fflags_r, input [2:0] frm_r);
  bit trace;
  longint c = 0;
  initial trace = $test$plusargs("trace");
  always @(posedge clk_i) if (!reset_i) c <= c + 1; else c <= 0;
  always @(negedge clk_i) if (trace && !reset_i) begin
    // an operand that is not valid is shown as 0: it can hold anything (X in a four-state simulator)
    if (|fflags_v_i) $display("[FFLAGS] c=%0d v=%b int=%b float=%b cur=%b", c, fflags_v_i,
                              fflags_v_i[0] ? fflags_i[0] : 5'b0, fflags_v_i[1] ? fflags_i[1] : 5'b0, fflags_r);
    if (v_i && (addr_i == 1 || addr_i == 2 || addr_i == 3))
      $display("[FCSR] c=%0d addr=%0d f3=%0d rs1=%0d data=%h cur=%b_%b", c, addr_i, funct3_i, rs1_i, data_i, frm_r, fflags_r);
  end
endmodule
bind fcsr tile_tb_fcsr_trace tile_tb_fcsr_trace_i (.*);

// Event counters bound into vanilla_core (printed at the end with +cov).
module tile_tb_cov
  (input clk_i, input reset_i, input [31:0] ev);
  localparam n = 32;
  longint cnt [n];
  // Count only after the core's first reset: before it, reset_i is 0 in a two-state simulator
  // and X in a four-state one.
  bit reset_seen = 0;
  always @(posedge clk_i) if (reset_i === 1'b1) reset_seen <= 1'b1;
  initial for (int i = 0; i < n; i++) cnt[i] = 0;
  always @(posedge clk_i) if (reset_seen && reset_i === 1'b0) for (int i = 0; i < n; i++) if (ev[i] === 1'b1) cnt[i] <= cnt[i] + 1;
  final if ($test$plusargs("cov")) begin
    $write("[COV]");
    for (int i = 0; i < n; i++) $write(" %0d", cnt[i]);
    $write("\n");
  end
endmodule
bind vanilla_core tile_tb_cov tile_tb_cov_i (.clk_i(clk_i), .reset_i(reset_i), .ev({
   1'b0                                                   // 31
  ,(aq_r & ~aq_clear)                                     // 30 aq held
  ,(float_rf_wen & fdiv_fsqrt_yumi_li)                    // 29 fdiv result written
  ,(int_sb_clear & ~stall_all)                            // 28
  ,(frs1_forward_v | frs2_forward_v | frs3_forward_v)     // 27 fp forward
  ,(rs1_forward_v & (rs1_forward_sel == 2))               // 26 wb forward
  ,(rs1_forward_v & (rs1_forward_sel == 1))               // 25 mem forward
  ,(rs1_forward_v & (rs1_forward_sel == 0))               // 24 exe forward
  ,(id_r.icache_miss & id_issue)                          // 23 icache miss issued
  ,float_remote_load_resp_force_i                         // 22
  ,int_remote_load_resp_force_i                           // 21
  ,(interrupt_ready & ~stall_all)                         // 20
  ,(exe_r.decode.is_mret_op & ~stall_all)                 // 19
  ,(jalr_mispredict & ~stall_all)                         // 18
  ,(branch_mispredict & ~stall_all)                       // 17
  ,stall_remote_flw_wb                                    // 16
  ,stall_ifetch_wait                                      // 15
  ,stall_remote_ld_wb                                     // 14
  ,stall_icache_store                                     // 13
  ,stall_barrier                                          // 12
  ,stall_fcsr                                             // 11
  ,stall_idiv_busy                                        // 10
  ,stall_fdiv_busy                                        // 9
  ,stall_remote_credit                                    // 8
  ,stall_remote_req                                       // 7
  ,stall_amo_rl                                           // 6
  ,stall_amo_aq                                           // 5
  ,stall_fence                                            // 4
  ,stall_lr_aq                                            // 3
  ,stall_bypass                                           // 2
  ,stall_depend_imul                                      // 1
  ,(stall_depend_long_op | stall_depend_local_load)       // 0
  }));

// End-of-run invariants: all credits back, nothing left scored (printed as [INV] at $finish).
module tile_tb_inv
  (input clk_i, input [1:0] rrc, input [5:0] used, input aq, input [31:0] isb, input [31:0] fsb, input reserved);
  final $display("[INV] remote_req_counter=%0d out_credits_used=%0d aq=%0d int_sb=%h float_sb=%h", rrc, used, aq, isb, fsb);
endmodule
bind vanilla_core tile_tb_inv tile_tb_inv_i (.clk_i(clk_i), .rrc(remote_req_counter_r), .used(out_credits_used_i), .aq(aq_r)
  ,.isb(int_sb.scoreboard_r), .fsb(float_sb.scoreboard_r), .reserved(reserved_r));

// Cross coverage: what the pipeline was doing in the cycle an interrupt was taken (printed with +cov).
module tile_tb_irqcov (input clk_i, input reset_i, input taken, input [15:0] sit);
  longint cnt [16];
  bit reset_seen = 0;
  always @(posedge clk_i) if (reset_i === 1'b1) reset_seen <= 1'b1;
  initial for (int i = 0; i < 16; i++) cnt[i] = 0;
  always @(posedge clk_i) if (reset_seen && reset_i === 1'b0 && taken === 1'b1) for (int i = 0; i < 16; i++) if (sit[i] === 1'b1) cnt[i] <= cnt[i] + 1;
  final if ($test$plusargs("cov")) begin
    $write("[IRQCOV]");
    for (int i = 0; i < 16; i++) $write(" %0d", cnt[i]);
    $write("\n");
  end
endmodule
bind vanilla_core tile_tb_irqcov tile_tb_irqcov_i (.clk_i(clk_i), .reset_i(reset_i), .taken(interrupt_ready & ~stall_all), .sit({
   1'b0
  ,(id_r.valid & id_r.decode.is_fp_op)                         // 14 FP op in ID
  ,(fpu1_v_r | fpu_float_v_lo)                                 // 13 FP op in the FPU stages
  ,(mem_ctrl_r.local_load)                                     // 12 local load in MEM
  ,(exe_r.valid & (lsu_remote_req_v_lo))                       // 11 remote request leaving EXE
  ,(id_r.decode.is_amo_op | exe_r.decode.is_amo_op)            // 10 AMO in ID/EXE
  ,aq_r                                                        // 9 aq held
  ,(id_r.decode.is_csr_op)                                     // 8 CSR instruction in ID (squashed)
  ,(~idiv_ready_and_lo | ~fdiv_fsqrt_ready_and_lo)             // 7 divider busy
  ,(|int_sb.scoreboard_r | (|float_sb.scoreboard_r))           // 6 remote/long op outstanding
  ,icache_miss                                                 // 5 IF sees a miss
  ,id_r.icache_miss                                            // 4 miss bubble in ID (squashed)
  ,(exe_r.decode.is_jal_op | exe_r.decode.is_jalr_op)          // 3 jal/jalr in EXE
  ,jalr_mispredict                                             // 2
  ,branch_mispredict                                           // 1
  ,stall_id                                                    // 0 ID stalled
  }));
