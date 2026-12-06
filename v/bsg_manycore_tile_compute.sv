/**
 *  bsg_manycore_tile_compute.sv
 *
 *  A compute tile with a 2D mesh router and, when ruche_factor_X_p > 0, half ruche X.
 *
 *  Each side has one array of horizontal links, [ruche_factor_X_p:0]:
 *    [0]     the link to the neighboring tile (router W/E)
 *    [1]     the ruche link that ends at this tile (router RW/RE)
 *    [2..R]  ruche links that pass through this tile
 *  With ruche_factor_X_p == 0 the array is [0:0] and the tile is a 2D mesh tile.
 *  The horizontal barrier links follow the same layout with barrier_ruche_factor_X_p.
 */

`include "bsg_manycore_defines.svh"

module bsg_manycore_tile_compute
  import bsg_noc_pkg::*; // { P=0, W,E,N,S }
  import bsg_mesh_router_pkg::*; // { RW=5, RE=6 }
  import bsg_manycore_pkg::*;
  #(`BSG_INV_PARAM(dmem_size_p )
    , `BSG_INV_PARAM(vcache_size_p )
    , `BSG_INV_PARAM(icache_entries_p )
    , `BSG_INV_PARAM(icache_tag_width_p )
    , `BSG_INV_PARAM(icache_block_size_in_words_p)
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
    // 1 or more
    , `BSG_INV_PARAM(barrier_ruche_factor_X_p)

    , `BSG_INV_PARAM(vcache_block_size_in_words_p)
    , `BSG_INV_PARAM(vcache_sets_p)
    , `BSG_INV_PARAM(ipoly_hashing_p)

    , localparam dims_lp = (ruche_factor_X_p > 0) ? 3 : 2
    , dirs_lp = (dims_lp*2)
    // The topology of the barrier network is matched to the one of manycore links, so that we don't add any additional timing path complexity.
    , parameter barrier_dirs_p=7
    , localparam barrier_lg_dirs_lp=`BSG_SAFE_CLOG2(barrier_dirs_p+1)

    , parameter stub_p = {dirs_lp{1'b0}}           // {re,rw,s,n,e,w}
    , repeater_output_p = {dirs_lp{1'b0}} // {re,rw,s,n,e,w}
    , hetero_type_p = 0
    , debug_p = 0

    , localparam link_sif_width_lp =
      `bsg_manycore_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
    , mesh_link_sif_width_lp =
      `bsg_manycore_mesh_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
  )
  (
    input clk_i
    , input reset_i
    , output logic reset_o

    // vertical links
    , input  [S:N][mesh_link_sif_width_lp-1:0] ver_link_i
    , output [S:N][mesh_link_sif_width_lp-1:0] ver_link_o

    // horizontal links: [0] neighbor, [1..R] ruche
    , input  [E:W][ruche_factor_X_p:0][mesh_link_sif_width_lp-1:0] hor_link_i
    , output [E:W][ruche_factor_X_p:0][mesh_link_sif_width_lp-1:0] hor_link_o

    // vertical barrier links
    , input  [S:N] ver_barrier_link_i
    , output [S:N] ver_barrier_link_o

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
  bsg_manycore_link_sif_s proc_link_sif_li, proc_link_sif_lo;
  // router ports, without P: {re,rw,s,n,e,w}
  bsg_manycore_link_sif_s [dirs_lp-1:0] links_sif_li, links_sif_lo;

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
    ,.fwd_use_credits_p(fwd_use_credits_lp)
    ,.fwd_fifo_els_p(fwd_fifo_els_lp)
    ,.rev_use_credits_p(rev_use_credits_lp)
    ,.rev_fifo_els_p(rev_fifo_els_lp)
  ) rtr (
    .clk_i(clk_i)
    ,.reset_i(reset_r)
    ,.links_sif_i(links_sif_li)
    ,.links_sif_o(links_sif_lo)
    ,.proc_link_sif_i(proc_link_sif_li)
    ,.proc_link_sif_o(proc_link_sif_lo)
    ,.global_x_i({pod_x_r, my_x_r})
    ,.global_y_i({pod_y_r, my_y_r})
  );


  logic [barrier_dirs_p-1:0] barr_data_li;
  logic [barrier_dirs_p-1:0] barr_data_lo;
  logic [barrier_dirs_p-1:0] barr_src_r_li;
  logic [barrier_lg_dirs_lp-1:0] barr_dest_r_li;
  bsg_barrier #(
    .dirs_p(barrier_dirs_p)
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
    ,.hetero_type_p(hetero_type_p)
    ,.num_tiles_x_p(num_tiles_x_p)
    ,.num_tiles_y_p(num_tiles_y_p)
    ,.vcache_block_size_in_words_p(vcache_block_size_in_words_p)
    ,.vcache_sets_p(vcache_sets_p)
    ,.fwd_fifo_els_p(fwd_fifo_els_lp[P])
    ,.rev_fifo_els_p(rev_fifo_els_lp[P])
    ,.barrier_dirs_p(barrier_dirs_p)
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


  // connect vertical links
  for (genvar d = int'(N); d <= S; d++) begin: vl
    bsg_manycore_mesh_link_adapter #(
      .addr_width_p(addr_width_p)
      ,.data_width_p(data_width_p)
      ,.x_cord_width_p(x_cord_width_p)
      ,.y_cord_width_p(y_cord_width_p)
      ,.hor_not_ver_p(0)
    ) adapter (
      .clk_i(clk_i)
      ,.reset_i(reset_r)
      ,.my_cord_i({pod_x_r, my_x_r})
      ,.link_i(links_sif_lo[d-1])
      ,.link_o(links_sif_li[d-1])
      ,.mesh_link_i(ver_link_i[d])
      ,.mesh_link_o(ver_link_o[d])
    );
  end


  // connect horizontal links that end at the router: [0] to W/E, [1] to RW/RE
  for (genvar d = W; d <= E; d++) begin: hl
    for (genvar c = 0; c <= `BSG_MIN(ruche_factor_X_p, 1); c++) begin: c
      // router port, without P
      localparam port_lp = ((c == 0) ? d : ((d == W) ? RW : RE)) - 1;

      bsg_manycore_mesh_link_adapter #(
        .addr_width_p(addr_width_p)
        ,.data_width_p(data_width_p)
        ,.x_cord_width_p(x_cord_width_p)
        ,.y_cord_width_p(y_cord_width_p)
        ,.hor_not_ver_p(1)
      ) adapter (
        .clk_i(clk_i)
        ,.reset_i(reset_r)
        ,.my_cord_i({pod_y_r, my_y_r})
        ,.link_i(links_sif_lo[port_lp])
        ,.link_o(links_sif_li[port_lp])
        ,.mesh_link_i(hor_link_i[d][c])
        ,.mesh_link_o(hor_link_o[d][c])
      );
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
  assign barr_data_li[N] = ver_barrier_link_i[N];
  assign barr_data_li[S] = ver_barrier_link_i[S];
  assign barr_data_li[RW] = hor_barrier_link_i[W][1];
  assign barr_data_li[RE] = hor_barrier_link_i[E][1];

  assign hor_barrier_link_o[W][0] = barr_data_lo[W];
  assign hor_barrier_link_o[E][0] = barr_data_lo[E];
  assign ver_barrier_link_o[N] = barr_data_lo[N];
  assign ver_barrier_link_o[S] = barr_data_lo[S];
  assign hor_barrier_link_o[W][1] = barr_data_lo[RW];
  assign hor_barrier_link_o[E][1] = barr_data_lo[RE];

  for (genvar c = 2; c <= barrier_ruche_factor_X_p; c++) begin: bf
    assign hor_barrier_link_o[W][c] = hor_barrier_link_i[E][c];
    assign hor_barrier_link_o[E][c] = hor_barrier_link_i[W][c];
  end


  // synopsys translate_off
  initial begin
    assert((ruche_factor_X_p == 0) || (ruche_factor_X_p >= 2))
      else $error("ruche_factor_X_p must be 0 (2D mesh) or at least 2.");
    assert(barrier_ruche_factor_X_p >= 1)
      else $error("barrier_ruche_factor_X_p must be at least 1.");
  end
  // synopsys translate_on


endmodule

`BSG_ABSTRACT_MODULE(bsg_manycore_tile_compute)
