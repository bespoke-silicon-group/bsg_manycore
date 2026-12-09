/**
 *    bsg_manycore_tile_compute_array.sv
 *
 *    A subarray of compute tiles: a 2D mesh with, when ruche_factor_X_p > 0, half ruche X.
 *
 *    The horizontal links on each side are [ruche_factor_X_p:0] per row: [0] is the
 *    neighbor link and [1..R] are the ruche links (see bsg_manycore_tile_compute).
 *    The horizontal links are row links (bsg_manycore_row_link_sif_s).
 *    The horizontal barrier links are [barrier_ruche_factor_X_p:0] per row.
 */

`include "bsg_manycore_defines.svh"

module bsg_manycore_tile_compute_array
  import bsg_manycore_pkg::*;
  import bsg_noc_pkg::*; // {P=0, W,E,N,S }
  #(`BSG_INV_PARAM(dmem_size_p ) // number of words in DMEM
    , `BSG_INV_PARAM(icache_entries_p ) // in words
    , `BSG_INV_PARAM(icache_tag_width_p )
    , `BSG_INV_PARAM(icache_block_size_in_words_p)

    , `BSG_INV_PARAM(num_vcache_rows_p)
    , `BSG_INV_PARAM(vcache_size_p ) // capacity per vcache in words
    , `BSG_INV_PARAM(vcache_block_size_in_words_p )
    , `BSG_INV_PARAM(vcache_sets_p )

    // 0 for a 2D mesh; otherwise 2 or more
    , `BSG_INV_PARAM(ruche_factor_X_p)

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

    // barrier ruche factor, 1 or more
    , `BSG_INV_PARAM(barrier_ruche_factor_X_p)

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

    // vertical -- {S,N}
    , input  [S:N][subarray_num_tiles_x_p-1:0][manycore_link_sif_width_lp-1:0] ver_link_sif_i
    , output [S:N][subarray_num_tiles_x_p-1:0][manycore_link_sif_width_lp-1:0] ver_link_sif_o

    // barrier links
    , input  [S:N][subarray_num_tiles_x_p-1:0] ver_barrier_link_i
    , output [S:N][subarray_num_tiles_x_p-1:0] ver_barrier_link_o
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
  bsg_manycore_link_sif_s [subarray_num_tiles_y_p-1:0][subarray_num_tiles_x_p-1:0][S:N] ver_link_in, ver_link_out;
  bsg_manycore_row_link_sif_s [subarray_num_tiles_y_p-1:0][subarray_num_tiles_x_p-1:0][E:W][ruche_factor_X_p:0] hor_link_in, hor_link_out;

  logic [subarray_num_tiles_y_p-1:0][subarray_num_tiles_x_p-1:0][x_cord_width_p-1:0] global_x_li, global_x_lo;
  logic [subarray_num_tiles_y_p-1:0][subarray_num_tiles_x_p-1:0][y_cord_width_p-1:0] global_y_li, global_y_lo;

  logic [subarray_num_tiles_y_p-1:0][subarray_num_tiles_x_p-1:0] reset_li, reset_lo;

  logic [subarray_num_tiles_y_p-1:0][subarray_num_tiles_x_p-1:0][S:N] ver_barrier_link_li, ver_barrier_link_lo;
  logic [subarray_num_tiles_y_p-1:0][subarray_num_tiles_x_p-1:0][E:W][barrier_ruche_factor_X_p:0] hor_barrier_link_li, hor_barrier_link_lo;

  for (genvar r = 0; r < subarray_num_tiles_y_p; r++) begin: y
    for (genvar c = 0; c < subarray_num_tiles_x_p; c++) begin: x
      bsg_manycore_tile_compute #(
        .dmem_size_p(dmem_size_p)
        ,.vcache_size_p(vcache_size_p)
        ,.icache_entries_p(icache_entries_p)
        ,.icache_tag_width_p(icache_tag_width_p)
        ,.icache_block_size_in_words_p(icache_block_size_in_words_p)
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
        ,.barrier_ruche_factor_X_p(barrier_ruche_factor_X_p)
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


  // stitch vertical links and vertical barrier links
  for (genvar r = 0; r < subarray_num_tiles_y_p; r++) begin: vr
    for (genvar c = 0; c < subarray_num_tiles_x_p; c++) begin: vc
      if (r == 0) begin: n
        assign ver_link_in[r][c][N] = ver_link_sif_i[N][c];
        assign ver_link_sif_o[N][c] = ver_link_out[r][c][N];
        assign ver_barrier_link_li[r][c][N] = ver_barrier_link_i[N][c];
        assign ver_barrier_link_o[N][c] = ver_barrier_link_lo[r][c][N];
      end
      else begin: nn
        assign ver_link_in[r][c][N] = ver_link_out[r-1][c][S];
        assign ver_barrier_link_li[r][c][N] = ver_barrier_link_lo[r-1][c][S];
      end

      if (r == subarray_num_tiles_y_p-1) begin: s
        assign ver_link_in[r][c][S] = ver_link_sif_i[S][c];
        assign ver_link_sif_o[S][c] = ver_link_out[r][c][S];
        assign ver_barrier_link_li[r][c][S] = ver_barrier_link_i[S][c];
        assign ver_barrier_link_o[S][c] = ver_barrier_link_lo[r][c][S];
      end
      else begin: sn
        assign ver_link_in[r][c][S] = ver_link_out[r+1][c][N];
        assign ver_barrier_link_li[r][c][S] = ver_barrier_link_lo[r+1][c][N];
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

endmodule

`BSG_ABSTRACT_MODULE(bsg_manycore_tile_compute_array)
