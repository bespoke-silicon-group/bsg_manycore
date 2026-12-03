/**
 *    bsg_manycore_pod_row.sv
 *
 *    A row of pods: a 2D mesh with, when ruche_factor_X_p > 0, ruche X and, when
 *    ruche_factor_Y_p > 0, ruche Y.
 *
 *    Each row of tiles has edge_links_lp horizontal links on each side of the pod row:
 *    [0] is the neighbor link and, when ruche_factor_X_p > 0, [1] is one ruche link
 *    (ruche link [2] of the pod on the west, [1] on the east). The other ruche links
 *    and the horizontal barrier links are tied off here. The vertical links,
 *    [ruche_factor_Y_p:0], and vertical barrier links, [barrier_ruche_factor_Y_p:0],
 *    of each pod leave the pod row (see bsg_manycore_pod).
 */


`include "bsg_manycore_defines.svh"

module bsg_manycore_pod_row
  import bsg_noc_pkg::*;
  import bsg_tag_pkg::*;
  import bsg_manycore_pkg::*;
  #(`BSG_INV_PARAM(num_tiles_x_p)
    , `BSG_INV_PARAM(num_tiles_y_p)
    , `BSG_INV_PARAM(pod_x_cord_width_p)
    , `BSG_INV_PARAM(pod_y_cord_width_p)
    , `BSG_INV_PARAM(x_cord_width_p)
    , `BSG_INV_PARAM(y_cord_width_p)
    , `BSG_INV_PARAM(addr_width_p)
    , `BSG_INV_PARAM(data_width_p)
    // 0 for a 2D mesh; otherwise 2 or more
    , `BSG_INV_PARAM(ruche_factor_X_p)
    // 0, or 2 or more with ruche_factor_X_p > 0
    , `BSG_INV_PARAM(ruche_factor_Y_p)
    // 0 or more
    , `BSG_INV_PARAM(barrier_ruche_factor_X_p)
    // 0 without ruche Y; otherwise 2 or more
    , `BSG_INV_PARAM(barrier_ruche_factor_Y_p)
    , num_subarray_x_p=1
    , num_subarray_y_p=1
    , num_vcache_rows_p=1

    , `BSG_INV_PARAM(dmem_size_p)
    , `BSG_INV_PARAM(icache_entries_p)
    , `BSG_INV_PARAM(icache_tag_width_p)
    , `BSG_INV_PARAM(icache_block_size_in_words_p)
    , `BSG_INV_PARAM(icache_ways_p) // icache associativity, a power of 2

    , `BSG_INV_PARAM(vcache_addr_width_p)
    , `BSG_INV_PARAM(vcache_data_width_p)
    , `BSG_INV_PARAM(vcache_ways_p)
    , `BSG_INV_PARAM(vcache_sets_p)
    , `BSG_INV_PARAM(vcache_block_size_in_words_p)
    , `BSG_INV_PARAM(vcache_size_p)
    , `BSG_INV_PARAM(vcache_dma_data_width_p)
    , `BSG_INV_PARAM(vcache_word_tracking_p)
    , `BSG_INV_PARAM(ipoly_hashing_p)

    , wh_ruche_factor_p=2 // only support 2 for now
    , `BSG_INV_PARAM(wh_cid_width_p)
    , `BSG_INV_PARAM(wh_flit_width_p)
    , `BSG_INV_PARAM(wh_cord_width_p)
    , `BSG_INV_PARAM(wh_len_width_p)

    // number of pods to instantiate
    , `BSG_INV_PARAM(num_pods_x_p)

    , localparam x_subcord_width_lp=`BSG_SAFE_CLOG2(num_tiles_x_p)
    , y_subcord_width_lp=`BSG_SAFE_CLOG2(num_tiles_y_p)

    // subarray num clk ports
    , parameter num_clk_ports_p=1 

    , localparam wh_link_sif_width_lp = 
      `bsg_ready_and_link_sif_width(wh_flit_width_p)
    , manycore_link_sif_width_lp =
      `bsg_manycore_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
    , manycore_row_link_sif_width_lp =
      `bsg_manycore_row_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
    // horizontal links per row on each side: the neighbor link, and one ruche link
    , edge_links_lp = (ruche_factor_X_p > 0) ? 2 : 1

    // This is used to define heterogeneous arrays. Each index defines
    // the type of an X/Y coordinate in the array. This is a vector of
    // num_tiles_x_p*num_tiles_y_p ints; type "0" is the
    // default. See bsg_manycore_hetero_socket.v for more types.
    `ifndef SYNTHESIS
    , parameter int hetero_type_vec_p [0:(num_tiles_y_p*num_tiles_x_p) - 1]  = '{default:0}
    `endif
  )
  (
    input clk_i
    , input [num_pods_x_p-1:0][num_tiles_x_p-1:0] reset_i
    
    // vertical router links: [0] neighbor, [1..R] ruche
    , input  [S:N][num_pods_x_p-1:0][num_tiles_x_p-1:0][ruche_factor_Y_p:0][manycore_link_sif_width_lp-1:0] ver_link_sif_i
    , output [S:N][num_pods_x_p-1:0][num_tiles_x_p-1:0][ruche_factor_Y_p:0][manycore_link_sif_width_lp-1:0] ver_link_sif_o

    // vertical barrier links: [0] neighbor, [1..B] ruche
    , input  [S:N][num_pods_x_p-1:0][num_tiles_x_p-1:0][barrier_ruche_factor_Y_p:0] ver_barrier_link_i
    , output [S:N][num_pods_x_p-1:0][num_tiles_x_p-1:0][barrier_ruche_factor_Y_p:0] ver_barrier_link_o

    // vcache wormhole links
    , input  [E:W][S:N][num_vcache_rows_p-1:0][wh_ruche_factor_p-1:0][wh_link_sif_width_lp-1:0] wh_link_sif_i
    , output [E:W][S:N][num_vcache_rows_p-1:0][wh_ruche_factor_p-1:0][wh_link_sif_width_lp-1:0] wh_link_sif_o

    // horizontal links: [0] neighbor, [1] ruche
    , input  [E:W][num_tiles_y_p-1:0][edge_links_lp-1:0][manycore_row_link_sif_width_lp-1:0] hor_link_sif_i
    , output [E:W][num_tiles_y_p-1:0][edge_links_lp-1:0][manycore_row_link_sif_width_lp-1:0] hor_link_sif_o

    // global coordinates
    , input [num_pods_x_p-1:0][num_tiles_x_p-1:0][x_cord_width_p-1:0] global_x_i
    , input [num_pods_x_p-1:0][num_tiles_x_p-1:0][y_cord_width_p-1:0] global_y_i
  );


  `declare_bsg_manycore_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  `declare_bsg_manycore_row_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  `declare_bsg_ready_and_link_sif_s(wh_flit_width_p, wh_link_sif_s);



  // Instantiate pods
  bsg_manycore_row_link_sif_s [num_pods_x_p-1:0][E:W][num_tiles_y_p-1:0][ruche_factor_X_p:0] hor_link_sif_li;
  bsg_manycore_row_link_sif_s [num_pods_x_p-1:0][E:W][num_tiles_y_p-1:0][ruche_factor_X_p:0] hor_link_sif_lo;
  bsg_manycore_link_sif_s [num_pods_x_p-1:0][S:N][num_tiles_x_p-1:0][ruche_factor_Y_p:0] ver_link_sif_li;
  bsg_manycore_link_sif_s [num_pods_x_p-1:0][S:N][num_tiles_x_p-1:0][ruche_factor_Y_p:0] ver_link_sif_lo;
  wh_link_sif_s [num_pods_x_p-1:0][S:N][E:W][num_vcache_rows_p-1:0][wh_ruche_factor_p-1:0] wh_link_sif_li;
  wh_link_sif_s [num_pods_x_p-1:0][S:N][E:W][num_vcache_rows_p-1:0][wh_ruche_factor_p-1:0] wh_link_sif_lo;
  logic [num_pods_x_p-1:0][E:W][num_tiles_y_p-1:0][barrier_ruche_factor_X_p:0] hor_barrier_link_li, hor_barrier_link_lo;
  logic [num_pods_x_p-1:0][S:N][num_tiles_x_p-1:0][barrier_ruche_factor_Y_p:0] ver_barrier_link_li, ver_barrier_link_lo;

  for (genvar x = 0; x < num_pods_x_p; x++) begin: px

    bsg_manycore_pod #(
      .num_tiles_x_p(num_tiles_x_p)
      ,.num_tiles_y_p(num_tiles_y_p)
      ,.pod_x_cord_width_p(pod_x_cord_width_p)
      ,.pod_y_cord_width_p(pod_y_cord_width_p)
      ,.x_cord_width_p(x_cord_width_p)
      ,.y_cord_width_p(y_cord_width_p)
      ,.addr_width_p(addr_width_p)
      ,.data_width_p(data_width_p)
      ,.ruche_factor_X_p(ruche_factor_X_p)
      ,.ruche_factor_Y_p(ruche_factor_Y_p)
      ,.barrier_ruche_factor_X_p(barrier_ruche_factor_X_p)
      ,.barrier_ruche_factor_Y_p(barrier_ruche_factor_Y_p)
      
      ,.num_subarray_x_p(num_subarray_x_p)
      ,.num_subarray_y_p(num_subarray_y_p)

      ,.dmem_size_p(dmem_size_p)
      ,.icache_entries_p(icache_entries_p)
      ,.icache_tag_width_p(icache_tag_width_p)
      ,.icache_block_size_in_words_p(icache_block_size_in_words_p)
      ,.icache_ways_p(icache_ways_p)
      ,.num_vcache_rows_p(num_vcache_rows_p)
      ,.vcache_addr_width_p(vcache_addr_width_p)
      ,.vcache_data_width_p(vcache_data_width_p)
      ,.vcache_ways_p(vcache_ways_p)
      ,.vcache_sets_p(vcache_sets_p)
      ,.vcache_block_size_in_words_p(vcache_block_size_in_words_p)
      ,.vcache_size_p(vcache_size_p)
      ,.vcache_dma_data_width_p(vcache_dma_data_width_p)
      ,.vcache_word_tracking_p(vcache_word_tracking_p)
      ,.ipoly_hashing_p(ipoly_hashing_p)

      ,.wh_ruche_factor_p(wh_ruche_factor_p)
      ,.wh_cid_width_p(wh_cid_width_p)
      ,.wh_flit_width_p(wh_flit_width_p)
      ,.wh_cord_width_p(wh_cord_width_p)
      ,.wh_len_width_p(wh_len_width_p)

        `ifndef SYNTHESIS
      ,.hetero_type_vec_p(hetero_type_vec_p)
        `endif

      ,.num_clk_ports_p(num_clk_ports_p)
    ) pod (
      .clk_i(clk_i)
      ,.reset_i(reset_i[x])

      ,.hor_link_sif_i(hor_link_sif_li[x])
      ,.hor_link_sif_o(hor_link_sif_lo[x])
      ,.ver_link_sif_i(ver_link_sif_li[x])
      ,.ver_link_sif_o(ver_link_sif_lo[x])
      ,.hor_barrier_link_i(hor_barrier_link_li[x])
      ,.hor_barrier_link_o(hor_barrier_link_lo[x])
      ,.ver_barrier_link_i(ver_barrier_link_li[x])
      ,.ver_barrier_link_o(ver_barrier_link_lo[x])

      ,.north_wh_link_sif_i(wh_link_sif_li[x][N])
      ,.north_wh_link_sif_o(wh_link_sif_lo[x][N])
      ,.south_wh_link_sif_i(wh_link_sif_li[x][S])
      ,.south_wh_link_sif_o(wh_link_sif_lo[x][S])

      ,.global_x_i(global_x_i[x])
      ,.global_y_i(global_y_i[x])
    );


    // connect vertical local links to north
    assign ver_link_sif_o[N][x] = ver_link_sif_lo[x][N];
    assign ver_link_sif_li[x][N] = ver_link_sif_i[N][x];

    // connect vertical local_links to south
    assign ver_link_sif_o[S][x] = ver_link_sif_lo[x][S];
    assign ver_link_sif_li[x][S] = ver_link_sif_i[S][x];

    // connect vertical barrier links
    assign ver_barrier_link_o[N][x] = ver_barrier_link_lo[x][N];
    assign ver_barrier_link_li[x][N] = ver_barrier_link_i[N][x];
    assign ver_barrier_link_o[S][x] = ver_barrier_link_lo[x][S];
    assign ver_barrier_link_li[x][S] = ver_barrier_link_i[S][x];

    // connect horizontal links between pods
    if (x < num_pods_x_p-1) begin
      // manycore
      assign hor_link_sif_li[x][E] = hor_link_sif_lo[x+1][W];
      assign hor_link_sif_li[x+1][W] = hor_link_sif_lo[x][E];
      // barrier
      assign hor_barrier_link_li[x][E] = hor_barrier_link_lo[x+1][W];
      assign hor_barrier_link_li[x+1][W] = hor_barrier_link_lo[x][E];

      // vcache wh
      for (genvar m = N; m <= S; m++) begin
        assign wh_link_sif_li[x][m][E] = wh_link_sif_lo[x+1][m][W];
        assign wh_link_sif_li[x+1][m][W] = wh_link_sif_lo[x][m][E];
      end
    end
  end


  // connect horizontal links on the sides
  // Ruche links that are not connected are tied off to the value of an idle link
  // after its inverting ruche buffers.
  for (genvar y = 0; y < num_tiles_y_p; y++) begin: hs
    // neighbor links
    assign hor_link_sif_o[W][y][0] = hor_link_sif_lo[0][W][y][0];
    assign hor_link_sif_li[0][W][y][0] = hor_link_sif_i[W][y][0];
    assign hor_link_sif_o[E][y][0] = hor_link_sif_lo[num_pods_x_p-1][E][y][0];
    assign hor_link_sif_li[num_pods_x_p-1][E][y][0] = hor_link_sif_i[E][y][0];

    if (ruche_factor_X_p > 0) begin: r
      // West input
      // always connect [2] as is.
      // always tieoff [1] with 0.
      assign hor_link_sif_li[0][W][y][1] = '0; // tieoff
      assign hor_link_sif_li[0][W][y][2] = hor_link_sif_i[W][y][1];
      for (genvar r = 2; r < ruche_factor_X_p; r++) begin
        if (ruche_factor_X_p % 2 == 0) begin
          assign hor_link_sif_li[0][W][y][r+1] = ((r%2)==0) ? '0 : '1;
        end
        else begin
          assign hor_link_sif_li[0][W][y][r+1] = ((r%2)==0) ? '1 : '0;
        end
      end

      // West output
      // always connect [2] as is
      // other ports remain dangle.
      assign hor_link_sif_o[W][y][1] = hor_link_sif_lo[0][W][y][2];

      // East input
      // always connect [1] as is.
      // tieoff [r+1] with 0 if r is even.
      // tieoff [r+1] with 1 if r is odd.
      assign hor_link_sif_li[num_pods_x_p-1][E][y][1] = hor_link_sif_i[E][y][1];
      for (genvar r = 1; r < ruche_factor_X_p; r++) begin
        assign hor_link_sif_li[num_pods_x_p-1][E][y][r+1] = ((r%2) == 0) ? '0 : '1;
      end

      // East output
      // always connect [1] as is.
      // other ports remain dangle.
      assign hor_link_sif_o[E][y][1] = hor_link_sif_lo[num_pods_x_p-1][E][y][1];
    end
  end

  // connect wormhole ruche links to the outside
  // (hardcoded for wh ruche factor 2)
  // For north vcaches, the vcache row orders are reversed, so that the inner vcache layers appear at index 0.
  for (genvar j = 0; j < num_vcache_rows_p; j++) begin
    for (genvar r = 0; r < wh_ruche_factor_p; r++) begin
      // north VC row
      // west out
      assign wh_link_sif_o[W][N][j][r] = wh_link_sif_lo[0][N][W][num_vcache_rows_p-1-j][r];
      // west in
      assign wh_link_sif_li[0][N][W][num_vcache_rows_p-1-j][r] =  wh_link_sif_i[W][N][j][r];
      // east out
      assign wh_link_sif_o[E][N][j][r] =  wh_link_sif_lo[num_pods_x_p-1][N][E][num_vcache_rows_p-1-j][r];
      // east in
      assign wh_link_sif_li[num_pods_x_p-1][N][E][num_vcache_rows_p-1-j][r] =  wh_link_sif_i[E][N][j][r];

      // south VC row
      // west out
      assign wh_link_sif_o[W][S][j][r] =  wh_link_sif_lo[0][S][W][j][r];
      // west in
      assign wh_link_sif_li[0][S][W][j][r] =  wh_link_sif_i[W][S][j][r];
      // east out
      assign wh_link_sif_o[E][S][j][r] =  wh_link_sif_lo[num_pods_x_p-1][S][E][j][r];
      // east in
      assign wh_link_sif_li[num_pods_x_p-1][S][E][j][r] =  wh_link_sif_i[E][S][j][r];
    end
  end

  // Tieoff barrier links
  for (genvar y = 0; y < num_tiles_y_p; y++) begin: bt
    // neighbor
    assign hor_barrier_link_li[0][W][y][0] = 1'b0;
    assign hor_barrier_link_li[num_pods_x_p-1][E][y][0] = 1'b0;

    // ruche west
    if (barrier_ruche_factor_X_p > 0) begin: brw
      assign hor_barrier_link_li[0][W][y][1] = 1'b0;
    end
    for (genvar r = 1; r < barrier_ruche_factor_X_p; r++) begin
      if (barrier_ruche_factor_X_p % 2 == 0) begin
        assign hor_barrier_link_li[0][W][y][r+1] = ((r%2)==0) ? 1'b0 : 1'b1;
      end
      else begin
        assign hor_barrier_link_li[0][W][y][r+1] = ((r%2)==0) ? 1'b1 : 1'b0;
      end
    end

    // ruche east
    for (genvar r = 0; r < barrier_ruche_factor_X_p; r++) begin
      assign hor_barrier_link_li[num_pods_x_p-1][E][y][r+1] = ((r%2)==0) ? 1'b0 : 1'b1;
    end
  end

endmodule

`BSG_ABSTRACT_MODULE(bsg_manycore_pod_row)
