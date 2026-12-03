/**
 *  bsg_manycore_tile_compute.sv
 *
 *  A compute tile with a 2D mesh router; with ruche_factor_X_p > 0, ruche X (half
 *  ruche); with ruche_factor_Y_p > 0 as well, ruche Y (full ruche).
 *
 *  Each side has one array of horizontal links, [ruche_factor_X_p:0]:
 *    [0]     the link to the neighboring tile (router W/E)
 *    [1]     the ruche link that ends at this tile (router RW/RE)
 *    [2..R]  ruche links that pass through this tile
 *  With ruche_factor_X_p == 0 the array is [0:0] and the tile is a 2D mesh tile.
 *  The vertical links are [ruche_factor_Y_p:0] in the same way: [0] to N/S, [1] to
 *  RN/RS, [2..R] pass through.
 *  The horizontal links are row links (bsg_manycore_row_link_sif_s), the vertical
 *  links bsg_manycore_link_sif_s.
 *  The barrier links follow the same layout with barrier_ruche_factor_X_p and
 *  barrier_ruche_factor_Y_p. The barrier has P, W, E, N, S, then RW, RE when
 *  barrier_ruche_factor_X_p > 0, then RN, RS when barrier_ruche_factor_Y_p > 0.
 */

`include "bsg_manycore_defines.svh"

module bsg_manycore_tile_compute
  import bsg_noc_pkg::*; // { P=0, W,E,N,S }
  import bsg_mesh_router_pkg::*; // { RW=5, RE=6, RN=7, RS=8 }
  import bsg_manycore_pkg::*;
  #(`BSG_INV_PARAM(dmem_size_p )
    , `BSG_INV_PARAM(vcache_size_p )
    , `BSG_INV_PARAM(icache_entries_p )
    , `BSG_INV_PARAM(icache_tag_width_p )
    , `BSG_INV_PARAM(icache_block_size_in_words_p)
    , `BSG_INV_PARAM(icache_ways_p) // icache associativity, a power of 2
    , `BSG_INV_PARAM(x_cord_width_p )
    , `BSG_INV_PARAM(y_cord_width_p )
    , `BSG_INV_PARAM(pod_x_cord_width_p )
    , `BSG_INV_PARAM(pod_y_cord_width_p )

    // Number of tiles in a pod
    , `BSG_INV_PARAM(num_tiles_x_p)
    , `BSG_INV_PARAM(num_tiles_y_p)
    , localparam x_subcord_width_lp = `BSG_SAFE_CLOG2(num_tiles_x_p)
    , y_subcord_width_lp = `BSG_SAFE_CLOG2(num_tiles_y_p)

    , parameter `BSG_INV_PARAM(data_width_p )
    , `BSG_INV_PARAM(addr_width_p )

    // 0 for a 2D mesh; otherwise 2 or more
    , `BSG_INV_PARAM(ruche_factor_X_p)
    // 0, or 2 or more with ruche_factor_X_p > 0
    , `BSG_INV_PARAM(ruche_factor_Y_p)
    // 0 or more
    , `BSG_INV_PARAM(barrier_ruche_factor_X_p)
    // 0 with ruche_factor_Y_p == 0; otherwise 2 or more
    , `BSG_INV_PARAM(barrier_ruche_factor_Y_p)

    , `BSG_INV_PARAM(num_vcache_rows_p)
    , `BSG_INV_PARAM(vcache_block_size_in_words_p)
    , `BSG_INV_PARAM(vcache_sets_p)
    , `BSG_INV_PARAM(ipoly_hashing_p)

    , localparam dims_lp = (ruche_factor_Y_p > 0) ? 4 : ((ruche_factor_X_p > 0) ? 3 : 2)
    , dirs_lp = (dims_lp*2)
    // The topology of the barrier network is matched to the one of manycore links, so that we don't add any additional timing path complexity.
    , barrier_dirs_lp = (barrier_ruche_factor_Y_p > 0) ? 9 : ((barrier_ruche_factor_X_p > 0) ? 7 : 5)
    , barrier_lg_dirs_lp=`BSG_SAFE_CLOG2(barrier_dirs_lp+1)

    , parameter stub_p = {dirs_lp{1'b0}}           // {rs,rn,re,rw,s,n,e,w}
    , repeater_output_p = {dirs_lp{1'b0}} // {rs,rn,re,rw,s,n,e,w}
    , hetero_type_p = 0
    , debug_p = 0

    , localparam manycore_link_sif_width_lp =
      `bsg_manycore_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
    , manycore_row_link_sif_width_lp =
      `bsg_manycore_row_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
  )
  (
    input clk_i
    , input reset_i
    , output logic reset_o

    // vertical links: [0] neighbor, [1..R] ruche
    , input  [S:N][ruche_factor_Y_p:0][manycore_link_sif_width_lp-1:0] ver_link_i
    , output [S:N][ruche_factor_Y_p:0][manycore_link_sif_width_lp-1:0] ver_link_o

    // horizontal links: [0] neighbor, [1..R] ruche
    , input  [E:W][ruche_factor_X_p:0][manycore_row_link_sif_width_lp-1:0] hor_link_i
    , output [E:W][ruche_factor_X_p:0][manycore_row_link_sif_width_lp-1:0] hor_link_o

    // vertical barrier links: [0] neighbor, [1..B] ruche
    , input  [S:N][barrier_ruche_factor_Y_p:0] ver_barrier_link_i
    , output [S:N][barrier_ruche_factor_Y_p:0] ver_barrier_link_o

    // horizontal barrier links: [0] neighbor, [1..B] ruche
    , input  [E:W][barrier_ruche_factor_X_p:0] hor_barrier_link_i
    , output [E:W][barrier_ruche_factor_X_p:0] hor_barrier_link_o

    // tile coordinates
    , input [x_cord_width_p-1:0] global_x_i
    , input [y_cord_width_p-1:0] global_y_i
    , output logic [x_cord_width_p-1:0] global_x_o
    , output logic [y_cord_width_p-1:0] global_y_o
  );


  //-------------------------------------------
  //As the manycore will distribute across large area, it will take long
  //time for the reset signal to propgate. We should register the reset
  //signal in each tile
  logic reset_r;

  bsg_dff #(
    .width_p(1)
  ) dff_reset (
    .clk_i(clk_i)
    ,.data_i(reset_i)
    ,.data_o(reset_r)
  );

  assign reset_o = reset_r;

  // feedthrough coordinate bits
  logic [x_subcord_width_lp-1:0] my_x_r;
  logic [y_subcord_width_lp-1:0] my_y_r;
  logic [pod_x_cord_width_p-1:0] pod_x_r;
  logic [pod_y_cord_width_p-1:0] pod_y_r;


  bsg_dff #(
    .width_p(x_cord_width_p)
  ) dff_x (
    .clk_i(clk_i)
    ,.data_i(global_x_i)
    ,.data_o({pod_x_r, my_x_r})
  );

  bsg_dff #(
    .width_p(y_cord_width_p)
  ) dff_y (
    .clk_i(clk_i)
    ,.data_i(global_y_i)
    ,.data_o({pod_y_r, my_y_r})
  );

  assign global_x_o = {pod_x_r, my_x_r};
  // A one-row pod still reserves two local Y coordinates; the second is unused.
  // Step by two to reach the south cache (Y=2 to Y=4 here); ordinary rows advance by one.
  assign global_y_o = (y_cord_width_p)'(({pod_y_r, my_y_r}) + ((num_tiles_y_p == 1) ? 2 : 1));


  // For vanilla core (hetero type = 0), it uses credit interface for the P ports,
  // which has three-element fifo because the credit returns with one extra cycle delay.
  localparam p_use_credits_lp = (hetero_type_p == 0);
  localparam p_fifo_els_lp = (hetero_type_p == 0) ? 3 : 2;

  localparam fwd_use_credits_lp = (dirs_lp+1)'(p_use_credits_lp);
  localparam rev_use_credits_lp = (dirs_lp+1)'(p_use_credits_lp);

  typedef int fifo_els_t [dirs_lp:0];
  function automatic fifo_els_t fifo_els_f();
    fifo_els_t els;
    for (int i = 0; i <= dirs_lp; i++) begin
      els[i] = (i == P) ? p_fifo_els_lp : 2;
    end
    return els;
  endfunction
  localparam fifo_els_t fwd_fifo_els_lp = fifo_els_f();
  localparam fifo_els_t rev_fifo_els_lp = fifo_els_f();


  // Instantiate router and the socket.
  `declare_bsg_manycore_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  `declare_bsg_manycore_row_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  bsg_manycore_link_sif_s proc_link_sif_li, proc_link_sif_lo;
  // router row links {re,rw,e,w} (just {e,w} for a 2D mesh) and column links
  // {rs,rn,s,n} (just {s,n} without ruche Y)
  localparam row_links_lp = (dims_lp > 2) ? 4 : 2;
  localparam col_links_lp = (dims_lp > 3) ? 4 : 2;
  bsg_manycore_row_link_sif_s [row_links_lp-1:0] row_links_sif_li, row_links_sif_lo;
  bsg_manycore_link_sif_s [col_links_lp-1:0] col_links_sif_li, col_links_sif_lo;

  bsg_manycore_mesh_node #(
    .stub_p(stub_p)
    ,.dims_p(dims_lp)
    ,.x_cord_width_p(x_cord_width_p)
    ,.y_cord_width_p(y_cord_width_p)
    ,.data_width_p(data_width_p)
    ,.addr_width_p(addr_width_p)
    ,.debug_p(debug_p)
    ,.repeater_output_p(repeater_output_p) // select buffer for this particular node
    ,.ruche_factor_X_p(ruche_factor_X_p)
    ,.ruche_factor_Y_p(ruche_factor_Y_p)
    ,.fwd_use_credits_p(fwd_use_credits_lp)
    ,.fwd_fifo_els_p(fwd_fifo_els_lp)
    ,.rev_use_credits_p(rev_use_credits_lp)
    ,.rev_fifo_els_p(rev_fifo_els_lp)
  ) rtr (
    .clk_i(clk_i)
    ,.reset_i(reset_r)
    ,.row_links_sif_i(row_links_sif_li)
    ,.row_links_sif_o(row_links_sif_lo)
    ,.col_links_sif_i(col_links_sif_li)
    ,.col_links_sif_o(col_links_sif_lo)
    ,.proc_link_sif_i(proc_link_sif_li)
    ,.proc_link_sif_o(proc_link_sif_lo)
    ,.global_x_i({pod_x_r, my_x_r})
    ,.global_y_i({pod_y_r, my_y_r})
  );


  logic [barrier_dirs_lp-1:0] barr_data_li;
  logic [barrier_dirs_lp-1:0] barr_data_lo;
  logic [barrier_dirs_lp-1:0] barr_src_r_li;
  logic [barrier_lg_dirs_lp-1:0] barr_dest_r_li;
  bsg_barrier #(
    .dirs_p(barrier_dirs_lp)
  ) barr (
    .clk_i(clk_i)
    ,.reset_i(reset_r)
    ,.data_i(barr_data_li)
    ,.data_o(barr_data_lo)
    ,.src_r_i(barr_src_r_li)
    ,.dest_r_i(barr_dest_r_li)
  );


  bsg_manycore_hetero_socket #(
    .x_cord_width_p(x_cord_width_p)
    ,.y_cord_width_p(y_cord_width_p)
    ,.pod_x_cord_width_p(pod_x_cord_width_p)
    ,.pod_y_cord_width_p(pod_y_cord_width_p)
    ,.data_width_p(data_width_p)
    ,.addr_width_p(addr_width_p)
    ,.dmem_size_p(dmem_size_p)
    ,.vcache_size_p(vcache_size_p)
    ,.icache_entries_p(icache_entries_p)
    ,.icache_tag_width_p(icache_tag_width_p)
    ,.icache_block_size_in_words_p(icache_block_size_in_words_p)
    ,.icache_ways_p(icache_ways_p)
    ,.hetero_type_p(hetero_type_p)
    ,.num_tiles_x_p(num_tiles_x_p)
    ,.num_tiles_y_p(num_tiles_y_p)
    ,.num_vcache_rows_p(num_vcache_rows_p)
    ,.vcache_block_size_in_words_p(vcache_block_size_in_words_p)
    ,.vcache_sets_p(vcache_sets_p)
    ,.fwd_fifo_els_p(fwd_fifo_els_lp[P])
    ,.rev_fifo_els_p(rev_fifo_els_lp[P])
    ,.barrier_dirs_p(barrier_dirs_lp)
    ,.ipoly_hashing_p(ipoly_hashing_p)
    ,.debug_p(debug_p)
  ) proc (
    .clk_i(clk_i)
    ,.reset_i(reset_r)

    ,.link_sif_i(proc_link_sif_lo)
    ,.link_sif_o(proc_link_sif_li)

    ,.barrier_data_i(barr_data_lo[0])
    ,.barrier_data_o(barr_data_li[0])
    ,.barrier_src_r_o(barr_src_r_li)
    ,.barrier_dest_r_o(barr_dest_r_li)

    ,.pod_x_i(pod_x_r)
    ,.pod_y_i(pod_y_r)

    ,.my_x_i(my_x_r)
    ,.my_y_i(my_y_r)
`ifdef BSG_VERILATOR_PROFILE_PORTS
    ,.profiler_global_ctr_i($root.`HOST_MODULE_PATH.global_ctr[31:0])
    ,.profiler_print_stat_v_i($root.`HOST_MODULE_PATH.print_stat_v)
    ,.profiler_print_stat_tag_i($root.`HOST_MODULE_PATH.print_stat_tag)
    ,.profiler_trace_en_i($root.`HOST_MODULE_PATH.trace_en)
`endif
  );


  // connect vertical links that end at the router: [0] to N/S, [1] to RN/RS
  for (genvar d = N; d <= S; d++) begin: vl
    for (genvar c = 0; c <= `BSG_MIN(ruche_factor_Y_p, 1); c++) begin: vc
      // router column link: N, S, RN, RS
      localparam port_lp = (d - N) + (2 * c);
      assign col_links_sif_li[port_lp] = ver_link_i[d][c];
      assign ver_link_o[d][c] = col_links_sif_lo[port_lp];
    end
  end

  // vertical ruche links that pass through
  for (genvar c = 2; c <= ruche_factor_Y_p; c++) begin: vf
    assign ver_link_o[S][c] = ver_link_i[N][c];
    assign ver_link_o[N][c] = ver_link_i[S][c];
  end


  // connect horizontal links that end at the router: [0] to W/E, [1] to RW/RE
  for (genvar d = W; d <= E; d++) begin: hl
    for (genvar c = 0; c <= `BSG_MIN(ruche_factor_X_p, 1); c++) begin: hc
      // router row link: W, E, RW, RE
      localparam port_lp = (d - W) + (2 * c);
      assign row_links_sif_li[port_lp] = hor_link_i[d][c];
      assign hor_link_o[d][c] = row_links_sif_lo[port_lp];
    end
  end

  // ruche links that pass through
  for (genvar c = 2; c <= ruche_factor_X_p; c++) begin: hf
    assign hor_link_o[E][c] = hor_link_i[W][c];
    assign hor_link_o[W][c] = hor_link_i[E][c];
  end


  // connect barrier links
  assign barr_data_li[W] = hor_barrier_link_i[W][0];
  assign barr_data_li[E] = hor_barrier_link_i[E][0];
  assign barr_data_li[N] = ver_barrier_link_i[N][0];
  assign barr_data_li[S] = ver_barrier_link_i[S][0];

  assign hor_barrier_link_o[W][0] = barr_data_lo[W];
  assign hor_barrier_link_o[E][0] = barr_data_lo[E];
  assign ver_barrier_link_o[N][0] = barr_data_lo[N];
  assign ver_barrier_link_o[S][0] = barr_data_lo[S];

  if (barrier_ruche_factor_X_p > 0) begin: brx
    assign barr_data_li[RW] = hor_barrier_link_i[W][1];
    assign barr_data_li[RE] = hor_barrier_link_i[E][1];
    assign hor_barrier_link_o[W][1] = barr_data_lo[RW];
    assign hor_barrier_link_o[E][1] = barr_data_lo[RE];
  end

  for (genvar c = 2; c <= barrier_ruche_factor_X_p; c++) begin: bf
    assign hor_barrier_link_o[W][c] = hor_barrier_link_i[E][c];
    assign hor_barrier_link_o[E][c] = hor_barrier_link_i[W][c];
  end

  if (barrier_ruche_factor_Y_p > 0) begin: bry
    assign barr_data_li[RN] = ver_barrier_link_i[N][1];
    assign barr_data_li[RS] = ver_barrier_link_i[S][1];
    assign ver_barrier_link_o[N][1] = barr_data_lo[RN];
    assign ver_barrier_link_o[S][1] = barr_data_lo[RS];
  end

  for (genvar c = 2; c <= barrier_ruche_factor_Y_p; c++) begin: bvf
    assign ver_barrier_link_o[N][c] = ver_barrier_link_i[S][c];
    assign ver_barrier_link_o[S][c] = ver_barrier_link_i[N][c];
  end


  // synopsys translate_off
  initial begin
    assert((ruche_factor_X_p == 0) || (ruche_factor_X_p >= 2))
      else $error("ruche_factor_X_p must be 0 (2D mesh) or at least 2.");
    assert((ruche_factor_Y_p == 0) || ((ruche_factor_Y_p >= 2) && (ruche_factor_X_p > 0)))
      else $error("ruche_factor_Y_p must be 0, or at least 2 with ruche_factor_X_p > 0.");
    assert(((ruche_factor_Y_p == 0) && (barrier_ruche_factor_Y_p == 0))
           || ((ruche_factor_Y_p > 0) && (barrier_ruche_factor_Y_p >= 2) && (barrier_ruche_factor_X_p > 0)))
      else $error("barrier_ruche_factor_Y_p must be 0 without ruche Y; with ruche Y, at least 2, with barrier_ruche_factor_X_p > 0.");
  end
  // synopsys translate_on


endmodule

`BSG_ABSTRACT_MODULE(bsg_manycore_tile_compute)
