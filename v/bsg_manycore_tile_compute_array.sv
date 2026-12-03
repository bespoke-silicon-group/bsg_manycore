/**
 *    bsg_manycore_tile_compute_array.sv
 *
 *    A subarray of compute tiles: a 2D mesh with, when ruche_factor_X_p > 0, ruche X
 *    and, when ruche_factor_Y_p > 0, ruche Y.
 *
 *    The horizontal links on each side are [ruche_factor_X_p:0] per row: [0] is the
 *    neighbor link and [1..R] are the ruche links (see bsg_manycore_tile_compute).
 *    The vertical links are [ruche_factor_Y_p:0] per column in the same way, and the
 *    barrier links [barrier_ruche_factor_X_p:0] and [barrier_ruche_factor_Y_p:0].
 *    The horizontal links are row links (bsg_manycore_row_link_sif_s).
 */

`include "bsg_manycore_defines.svh"

module bsg_manycore_tile_compute_array
  import bsg_manycore_pkg::*;
  import bsg_noc_pkg::*; // {P=0, W,E,N,S }
  #(`BSG_INV_PARAM(dmem_size_p ) // number of words in DMEM
    , `BSG_INV_PARAM(icache_entries_p ) // in words
    , `BSG_INV_PARAM(icache_tag_width_p )
    , `BSG_INV_PARAM(icache_block_size_in_words_p)
    , `BSG_INV_PARAM(icache_ways_p) // icache associativity, a power of 2

    , `BSG_INV_PARAM(num_vcache_rows_p)
    , `BSG_INV_PARAM(vcache_size_p ) // capacity per vcache in words
    , `BSG_INV_PARAM(vcache_block_size_in_words_p )
    , `BSG_INV_PARAM(vcache_sets_p )

    // 0 for a 2D mesh; otherwise 2 or more
    , `BSG_INV_PARAM(ruche_factor_X_p)
    // 0, or 2 or more with ruche_factor_X_p > 0
    , `BSG_INV_PARAM(ruche_factor_Y_p)

    // Number of tiles in the entire pod
    , `BSG_INV_PARAM(parameter int num_tiles_x_p)
    , `BSG_INV_PARAM(parameter int num_tiles_y_p)

    // Number of tiles in this subarray.
    , `BSG_INV_PARAM(subarray_num_tiles_x_p)
    , `BSG_INV_PARAM(subarray_num_tiles_y_p)

    // This is used to define heterogeneous arrays. Each index defines
    // the type of an X/Y coordinate in the array. This is a vector of
    // num_tiles_x_p*num_tiles_y_p ints; type "0" is the
    // default. See bsg_manycore_hetero_socket.v for more types.
    , parameter int hetero_type_vec_p [0:(subarray_num_tiles_y_p*subarray_num_tiles_x_p) - 1]  = '{default:0}

    // this is the addr width on the manycore network packet (word addr).
    // also known as endpoint physical address (EPA).
    , `BSG_INV_PARAM(addr_width_p )
    , `BSG_INV_PARAM(data_width_p ) // 32

    // barrier ruche factors, 0 or more; Y is 0 without ruche Y, otherwise 2 or more
    , `BSG_INV_PARAM(barrier_ruche_factor_X_p)
    , `BSG_INV_PARAM(barrier_ruche_factor_Y_p)

    // IPOLY hashing
    , `BSG_INV_PARAM(ipoly_hashing_p)

    // global coordinate width
    // global_x/y_i
    // pod_*_cord_width_p  and *_subcord_width_p should sum up to *_cord_width_p.
    , `BSG_INV_PARAM(y_cord_width_p)
    , `BSG_INV_PARAM(x_cord_width_p)

    // pod coordinate width
    // pod_x/y_i
    , `BSG_INV_PARAM(pod_y_cord_width_p)
    , `BSG_INV_PARAM(pod_x_cord_width_p)

    , num_clk_ports_p=1

    // coordinate within a pod
    // my_x/y_i
    // A multiple of these modules can be instantiated within a pod as a subarray to form a larger array.
    , localparam y_subcord_width_lp=`BSG_SAFE_CLOG2(num_tiles_y_p)
    , x_subcord_width_lp=`BSG_SAFE_CLOG2(num_tiles_x_p)

    , manycore_link_sif_width_lp =
      `bsg_manycore_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
    , manycore_row_link_sif_width_lp =
      `bsg_manycore_row_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)

    // enable debugging
    , parameter debug_p = 0
  )
  (
    input [num_clk_ports_p-1:0] clk_i

    , input [subarray_num_tiles_x_p-1:0] reset_i
    , output logic [subarray_num_tiles_x_p-1:0] reset_o

    // horizontal -- {E,W}: [0] neighbor, [1..R] ruche
    , input  [E:W][subarray_num_tiles_y_p-1:0][ruche_factor_X_p:0][manycore_row_link_sif_width_lp-1:0] hor_link_sif_i
    , output [E:W][subarray_num_tiles_y_p-1:0][ruche_factor_X_p:0][manycore_row_link_sif_width_lp-1:0] hor_link_sif_o

    // vertical -- {S,N}: [0] neighbor, [1..R] ruche
    , input  [S:N][subarray_num_tiles_x_p-1:0][ruche_factor_Y_p:0][manycore_link_sif_width_lp-1:0] ver_link_sif_i
    , output [S:N][subarray_num_tiles_x_p-1:0][ruche_factor_Y_p:0][manycore_link_sif_width_lp-1:0] ver_link_sif_o

    // barrier links
    , input  [S:N][subarray_num_tiles_x_p-1:0][barrier_ruche_factor_Y_p:0] ver_barrier_link_i
    , output [S:N][subarray_num_tiles_x_p-1:0][barrier_ruche_factor_Y_p:0] ver_barrier_link_o
    , input  [E:W][subarray_num_tiles_y_p-1:0][barrier_ruche_factor_X_p:0] hor_barrier_link_i
    , output [E:W][subarray_num_tiles_y_p-1:0][barrier_ruche_factor_X_p:0] hor_barrier_link_o

    // global coordinates
    , input [subarray_num_tiles_x_p-1:0][x_cord_width_p-1:0] global_x_i
    , input [subarray_num_tiles_x_p-1:0][y_cord_width_p-1:0] global_y_i
    , output [subarray_num_tiles_x_p-1:0][x_cord_width_p-1:0] global_x_o
    , output [subarray_num_tiles_x_p-1:0][y_cord_width_p-1:0] global_y_o
  );

  // synopsys translate_off
  initial begin
    assert ((subarray_num_tiles_x_p > 0) && (subarray_num_tiles_y_p > 0))
      else $error("num_tiles_x_p and num_tiles_y_p must be positive constants");
    $display("## ----------------------------------------------------------------");
    $display("## MANYCORE HETERO TYPE CONFIGURATIONS");
    $display("## ----------------------------------------------------------------");
    for (integer i=0; i < subarray_num_tiles_y_p; i++) begin
      $write("## ");
      for(integer j=0; j < subarray_num_tiles_x_p; j++) begin
        $write("%0d,", hetero_type_vec_p[i * subarray_num_tiles_x_p + j]);
      end
      $write("\n");
    end
    $display("## ----------------------------------------------------------------");
  end
  // synopsys translate_on


  // Instantiate tiles.
  `declare_bsg_manycore_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  `declare_bsg_manycore_row_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  bsg_manycore_link_sif_s [subarray_num_tiles_y_p-1:0][subarray_num_tiles_x_p-1:0][S:N][ruche_factor_Y_p:0] ver_link_in, ver_link_out;
  bsg_manycore_row_link_sif_s [subarray_num_tiles_y_p-1:0][subarray_num_tiles_x_p-1:0][E:W][ruche_factor_X_p:0] hor_link_in, hor_link_out;

  logic [subarray_num_tiles_y_p-1:0][subarray_num_tiles_x_p-1:0][x_cord_width_p-1:0] global_x_li, global_x_lo;
  logic [subarray_num_tiles_y_p-1:0][subarray_num_tiles_x_p-1:0][y_cord_width_p-1:0] global_y_li, global_y_lo;

  logic [subarray_num_tiles_y_p-1:0][subarray_num_tiles_x_p-1:0] reset_li, reset_lo;

  logic [subarray_num_tiles_y_p-1:0][subarray_num_tiles_x_p-1:0][S:N][barrier_ruche_factor_Y_p:0] ver_barrier_link_li, ver_barrier_link_lo;
  logic [subarray_num_tiles_y_p-1:0][subarray_num_tiles_x_p-1:0][E:W][barrier_ruche_factor_X_p:0] hor_barrier_link_li, hor_barrier_link_lo;

  for (genvar r = 0; r < subarray_num_tiles_y_p; r++) begin: y
    for (genvar c = 0; c < subarray_num_tiles_x_p; c++) begin: x
      bsg_manycore_tile_compute #(
        .dmem_size_p(dmem_size_p)
        ,.vcache_size_p(vcache_size_p)
        ,.icache_entries_p(icache_entries_p)
        ,.icache_tag_width_p(icache_tag_width_p)
        ,.icache_block_size_in_words_p(icache_block_size_in_words_p)
        ,.icache_ways_p(icache_ways_p)
        ,.x_cord_width_p(x_cord_width_p)
        ,.y_cord_width_p(y_cord_width_p)
        ,.pod_x_cord_width_p(pod_x_cord_width_p)
        ,.pod_y_cord_width_p(pod_y_cord_width_p)
        ,.data_width_p(data_width_p)
        ,.addr_width_p(addr_width_p)
        ,.hetero_type_p(hetero_type_vec_p[(r*subarray_num_tiles_x_p)+c])
        ,.debug_p(debug_p)
        ,.num_tiles_x_p(num_tiles_x_p)
        ,.num_tiles_y_p(num_tiles_y_p)
        ,.num_vcache_rows_p(num_vcache_rows_p)
        ,.vcache_block_size_in_words_p(vcache_block_size_in_words_p)
        ,.vcache_sets_p(vcache_sets_p)
        ,.ruche_factor_X_p(ruche_factor_X_p)
        ,.ruche_factor_Y_p(ruche_factor_Y_p)
        ,.barrier_ruche_factor_X_p(barrier_ruche_factor_X_p)
        ,.barrier_ruche_factor_Y_p(barrier_ruche_factor_Y_p)
        ,.ipoly_hashing_p(ipoly_hashing_p)
      ) tile (
        .clk_i(clk_i[c/(subarray_num_tiles_x_p/num_clk_ports_p)])

        ,.reset_i(reset_li[r][c])
        ,.reset_o(reset_lo[r][c])

        ,.ver_link_i(ver_link_in[r][c])
        ,.ver_link_o(ver_link_out[r][c])
        ,.hor_link_i(hor_link_in[r][c])
        ,.hor_link_o(hor_link_out[r][c])

        ,.ver_barrier_link_i(ver_barrier_link_li[r][c])
        ,.ver_barrier_link_o(ver_barrier_link_lo[r][c])
        ,.hor_barrier_link_i(hor_barrier_link_li[r][c])
        ,.hor_barrier_link_o(hor_barrier_link_lo[r][c])

        ,.global_x_i(global_x_li[r][c])
        ,.global_y_i(global_y_li[r][c])
        ,.global_x_o(global_x_lo[r][c])
        ,.global_y_o(global_y_lo[r][c])
      );

      // connect north
      if (r == 0) begin
        assign global_x_li[r][c] = global_x_i[c];
        assign global_y_li[r][c] = global_y_i[c];

        assign reset_li[r][c] = reset_i[c];
      end

      // connect south
      if (r == subarray_num_tiles_y_p-1) begin
        assign global_x_o[c] = global_x_lo[r][c];
        assign global_y_o[c] = global_y_lo[r][c];

        assign reset_o[c] = reset_lo[r][c];
      end

      // connect between rows
      if (r < subarray_num_tiles_y_p-1) begin
        assign global_x_li[r+1][c] = global_x_lo[r][c];
        assign global_y_li[r+1][c] = global_y_lo[r][c];

        assign reset_li[r+1][c] = reset_lo[r][c];
      end

    end
  end


  // stitch vertical neighbor links [0] and vertical barrier links [0]
  for (genvar r = 0; r < subarray_num_tiles_y_p; r++) begin: vr
    for (genvar c = 0; c < subarray_num_tiles_x_p; c++) begin: vc
      if (r == 0) begin: n
        assign ver_link_in[r][c][N][0] = ver_link_sif_i[N][c][0];
        assign ver_link_sif_o[N][c][0] = ver_link_out[r][c][N][0];
        assign ver_barrier_link_li[r][c][N][0] = ver_barrier_link_i[N][c][0];
        assign ver_barrier_link_o[N][c][0] = ver_barrier_link_lo[r][c][N][0];
      end
      else begin: nn
        assign ver_link_in[r][c][N][0] = ver_link_out[r-1][c][S][0];
        assign ver_barrier_link_li[r][c][N][0] = ver_barrier_link_lo[r-1][c][S][0];
      end

      if (r == subarray_num_tiles_y_p-1) begin: s
        assign ver_link_in[r][c][S][0] = ver_link_sif_i[S][c][0];
        assign ver_link_sif_o[S][c][0] = ver_link_out[r][c][S][0];
        assign ver_barrier_link_li[r][c][S][0] = ver_barrier_link_i[S][c][0];
        assign ver_barrier_link_o[S][c][0] = ver_barrier_link_lo[r][c][S][0];
      end
      else begin: sn
        assign ver_link_in[r][c][S][0] = ver_link_out[r+1][c][N][0];
        assign ver_barrier_link_li[r][c][S][0] = ver_barrier_link_lo[r+1][c][N][0];
      end
    end
  end


  // stitch neighbor links [0]; the east edge is buffered
  for (genvar r = 0; r < subarray_num_tiles_y_p; r++) begin: lr
    for (genvar c = 0; c < subarray_num_tiles_x_p; c++) begin: lc
      if (c == 0) begin: w
        assign hor_link_in[r][c][W][0] = hor_link_sif_i[W][r][0];
        assign hor_link_sif_o[W][r][0] = hor_link_out[r][c][W][0];
        assign hor_barrier_link_li[r][c][W][0] = hor_barrier_link_i[W][r][0];
        assign hor_barrier_link_o[W][r][0] = hor_barrier_link_lo[r][c][W][0];
      end
      else begin: wn
        assign hor_link_in[r][c][W][0] = hor_link_out[r][c-1][E][0];
        assign hor_barrier_link_li[r][c][W][0] = hor_barrier_link_lo[r][c-1][E][0];
      end

      if (c == subarray_num_tiles_x_p-1) begin: e
        bsg_buf #(
          .width_p(manycore_row_link_sif_width_lp)
          ,.harden_p(1)
        ) lb_e (
          .i(hor_link_out[r][c][E][0])
          ,.o(hor_link_sif_o[E][r][0])
        );

        bsg_buf #(
          .width_p(manycore_row_link_sif_width_lp)
          ,.harden_p(1)
        ) lb_w (
          .i(hor_link_sif_i[E][r][0])
          ,.o(hor_link_in[r][c][E][0])
        );

        bsg_buf #(.width_p(1),.harden_p(1)) bb_e (
          .i(hor_barrier_link_lo[r][c][E][0])
          ,.o(hor_barrier_link_o[E][r][0])
        );
        bsg_buf #(.width_p(1),.harden_p(1)) bb_w (
          .i(hor_barrier_link_i[E][r][0])
          ,.o(hor_barrier_link_li[r][c][E][0])
        );
      end
      else begin: en
        assign hor_link_in[r][c][E][0] = hor_link_out[r][c+1][W][0];
        assign hor_barrier_link_li[r][c][E][0] = hor_barrier_link_lo[r][c+1][W][0];
      end
    end
  end


  // Ruche Connection Diagram:
  // For ruche factor 3
  // https://docs.google.com/presentation/d/1MdQODg7RtSm3qP2aIDhG5b7j58DfMFEDun-4yWoRzcw/edit#slide=id.p
  //
  // Ruche stage l is link [l+1]. Between two tiles, eastbound stage l becomes stage
  // (l+1)%R and westbound stage l becomes (l+R-1)%R, so that each link reaches the
  // router at [1] after R hops.

  // stitch ruche links
  for (genvar r = 0; r < subarray_num_tiles_y_p; r++) begin: rr
    for (genvar c = 0; c < subarray_num_tiles_x_p; c++) begin: rc
      for (genvar l = 0; l < ruche_factor_X_p; l++) begin: rl    // ruche stage
        localparam ch_lp = l+1;
        localparam ch_w_lp = ((l+ruche_factor_X_p-1) % ruche_factor_X_p)+1;
        localparam ch_e_lp = ((l+1) % ruche_factor_X_p)+1;

        if (c == subarray_num_tiles_x_p-1) begin: cl
          bsg_ruche_buffer #(
            .width_p(manycore_row_link_sif_width_lp)
            ,.ruche_factor_p(ruche_factor_X_p)
            ,.ruche_stage_p(l)
            ,.harden_p(1)
          ) rb_w (
            .i(hor_link_sif_i[E][r][ch_lp])
            ,.o(hor_link_in[r][c][E][ch_w_lp])
          );

          bsg_ruche_buffer #(
            .width_p(manycore_row_link_sif_width_lp)
            ,.ruche_factor_p(ruche_factor_X_p)
            ,.ruche_stage_p(l)
            ,.harden_p(1)
          ) rb_e (
            .i(hor_link_out[r][c][E][ch_lp])
            ,.o(hor_link_sif_o[E][r][ch_e_lp])
          );
        end
        else begin: cn
          bsg_ruche_buffer #(
            .width_p(manycore_row_link_sif_width_lp)
            ,.ruche_factor_p(ruche_factor_X_p)
            ,.ruche_stage_p(l)
            ,.harden_p(1)
          ) rb_w (
            .i(hor_link_out[r][c+1][W][ch_lp])
            ,.o(hor_link_in[r][c][E][ch_w_lp])
          );

          bsg_ruche_buffer #(
            .width_p(manycore_row_link_sif_width_lp)
            ,.ruche_factor_p(ruche_factor_X_p)
            ,.ruche_stage_p(l)
            ,.harden_p(1)
          ) rb_e (
            .i(hor_link_out[r][c][E][ch_lp])
            ,.o(hor_link_in[r][c+1][W][ch_e_lp])
          );
        end

        // west edge
        if (c == 0) begin: w
          assign hor_link_sif_o[W][r][ch_lp] = hor_link_out[r][c][W][ch_lp];
          assign hor_link_in[r][c][W][ch_lp] = hor_link_sif_i[W][r][ch_lp];
        end
      end
    end
  end


  // stitch barrier ruche links
  for (genvar r = 0; r < subarray_num_tiles_y_p; r++) begin: brr
    for (genvar c = 0; c < subarray_num_tiles_x_p; c++) begin: brc
      for (genvar l = 0; l < barrier_ruche_factor_X_p; l++) begin: brl
        localparam ch_lp = l+1;
        localparam ch_w_lp = ((l+barrier_ruche_factor_X_p-1) % barrier_ruche_factor_X_p)+1;
        localparam ch_e_lp = ((l+1) % barrier_ruche_factor_X_p)+1;

        if (c == subarray_num_tiles_x_p-1) begin: cl
          bsg_ruche_buffer #(
            .width_p(1)
            ,.ruche_factor_p(barrier_ruche_factor_X_p)
            ,.ruche_stage_p(l)
            ,.harden_p(1)
          ) brb_w (
            .i(hor_barrier_link_i[E][r][ch_lp])
            ,.o(hor_barrier_link_li[r][c][E][ch_w_lp])
          );

          bsg_ruche_buffer #(
            .width_p(1)
            ,.ruche_factor_p(barrier_ruche_factor_X_p)
            ,.ruche_stage_p(l)
            ,.harden_p(1)
          ) brb_e (
            .i(hor_barrier_link_lo[r][c][E][ch_lp])
            ,.o(hor_barrier_link_o[E][r][ch_e_lp])
          );
        end
        else begin: cn
          bsg_ruche_buffer #(
            .width_p(1)
            ,.ruche_factor_p(barrier_ruche_factor_X_p)
            ,.ruche_stage_p(l)
            ,.harden_p(1)
          ) brb_w (
            .i(hor_barrier_link_lo[r][c+1][W][ch_lp])
            ,.o(hor_barrier_link_li[r][c][E][ch_w_lp])
          );

          bsg_ruche_buffer #(
            .width_p(1)
            ,.ruche_factor_p(barrier_ruche_factor_X_p)
            ,.ruche_stage_p(l)
            ,.harden_p(1)
          ) brb_e (
            .i(hor_barrier_link_lo[r][c][E][ch_lp])
            ,.o(hor_barrier_link_li[r][c+1][W][ch_e_lp])
          );
        end

        // west edge
        if (c == 0) begin: w
          assign hor_barrier_link_o[W][r][ch_lp] = hor_barrier_link_lo[r][c][W][ch_lp];
          assign hor_barrier_link_li[r][c][W][ch_lp] = hor_barrier_link_i[W][r][ch_lp];
        end
      end
    end
  end


  // stitch vertical ruche links, as the horizontal ones: southbound stage l becomes
  // (l+1)%R and northbound stage l becomes (l+R-1)%R. The north edge is direct; the
  // south edge and the boundaries between rows are buffered.
  for (genvar r = 0; r < subarray_num_tiles_y_p; r++) begin: vrr
    for (genvar c = 0; c < subarray_num_tiles_x_p; c++) begin: vrc
      for (genvar l = 0; l < ruche_factor_Y_p; l++) begin: vrl    // ruche stage
        localparam ch_lp = l+1;
        localparam ch_n_lp = ((l+ruche_factor_Y_p-1) % ruche_factor_Y_p)+1;
        localparam ch_s_lp = ((l+1) % ruche_factor_Y_p)+1;

        if (r == subarray_num_tiles_y_p-1) begin: rl
          bsg_ruche_buffer #(
            .width_p(manycore_link_sif_width_lp)
            ,.ruche_factor_p(ruche_factor_Y_p)
            ,.ruche_stage_p(l)
            ,.harden_p(1)
          ) rb_n (
            .i(ver_link_sif_i[S][c][ch_lp])
            ,.o(ver_link_in[r][c][S][ch_n_lp])
          );

          bsg_ruche_buffer #(
            .width_p(manycore_link_sif_width_lp)
            ,.ruche_factor_p(ruche_factor_Y_p)
            ,.ruche_stage_p(l)
            ,.harden_p(1)
          ) rb_s (
            .i(ver_link_out[r][c][S][ch_lp])
            ,.o(ver_link_sif_o[S][c][ch_s_lp])
          );
        end
        else begin: rn
          bsg_ruche_buffer #(
            .width_p(manycore_link_sif_width_lp)
            ,.ruche_factor_p(ruche_factor_Y_p)
            ,.ruche_stage_p(l)
            ,.harden_p(1)
          ) rb_n (
            .i(ver_link_out[r+1][c][N][ch_lp])
            ,.o(ver_link_in[r][c][S][ch_n_lp])
          );

          bsg_ruche_buffer #(
            .width_p(manycore_link_sif_width_lp)
            ,.ruche_factor_p(ruche_factor_Y_p)
            ,.ruche_stage_p(l)
            ,.harden_p(1)
          ) rb_s (
            .i(ver_link_out[r][c][S][ch_lp])
            ,.o(ver_link_in[r+1][c][N][ch_s_lp])
          );
        end

        // north edge
        if (r == 0) begin: n
          assign ver_link_sif_o[N][c][ch_lp] = ver_link_out[r][c][N][ch_lp];
          assign ver_link_in[r][c][N][ch_lp] = ver_link_sif_i[N][c][ch_lp];
        end
      end
    end
  end


  // stitch vertical barrier ruche links
  for (genvar r = 0; r < subarray_num_tiles_y_p; r++) begin: bvr
    for (genvar c = 0; c < subarray_num_tiles_x_p; c++) begin: bvc
      for (genvar l = 0; l < barrier_ruche_factor_Y_p; l++) begin: bvl
        localparam ch_lp = l+1;
        localparam ch_n_lp = ((l+barrier_ruche_factor_Y_p-1) % barrier_ruche_factor_Y_p)+1;
        localparam ch_s_lp = ((l+1) % barrier_ruche_factor_Y_p)+1;

        if (r == subarray_num_tiles_y_p-1) begin: rl
          bsg_ruche_buffer #(
            .width_p(1)
            ,.ruche_factor_p(barrier_ruche_factor_Y_p)
            ,.ruche_stage_p(l)
            ,.harden_p(1)
          ) brb_n (
            .i(ver_barrier_link_i[S][c][ch_lp])
            ,.o(ver_barrier_link_li[r][c][S][ch_n_lp])
          );

          bsg_ruche_buffer #(
            .width_p(1)
            ,.ruche_factor_p(barrier_ruche_factor_Y_p)
            ,.ruche_stage_p(l)
            ,.harden_p(1)
          ) brb_s (
            .i(ver_barrier_link_lo[r][c][S][ch_lp])
            ,.o(ver_barrier_link_o[S][c][ch_s_lp])
          );
        end
        else begin: rn
          bsg_ruche_buffer #(
            .width_p(1)
            ,.ruche_factor_p(barrier_ruche_factor_Y_p)
            ,.ruche_stage_p(l)
            ,.harden_p(1)
          ) brb_n (
            .i(ver_barrier_link_lo[r+1][c][N][ch_lp])
            ,.o(ver_barrier_link_li[r][c][S][ch_n_lp])
          );

          bsg_ruche_buffer #(
            .width_p(1)
            ,.ruche_factor_p(barrier_ruche_factor_Y_p)
            ,.ruche_stage_p(l)
            ,.harden_p(1)
          ) brb_s (
            .i(ver_barrier_link_lo[r][c][S][ch_lp])
            ,.o(ver_barrier_link_li[r+1][c][N][ch_s_lp])
          );
        end

        // north edge
        if (r == 0) begin: n
          assign ver_barrier_link_o[N][c][ch_lp] = ver_barrier_link_lo[r][c][N][ch_lp];
          assign ver_barrier_link_li[r][c][N][ch_lp] = ver_barrier_link_i[N][c][ch_lp];
        end
      end
    end
  end

endmodule

`BSG_ABSTRACT_MODULE(bsg_manycore_tile_compute_array)
