/**
 *    bsg_manycore_top_crossbar.sv
 *
 *    One pod of vanilla cores on bsg_manycore_crossbar instead of the mesh.
 *
 *    The crossbar has a port for every coordinate in a box, port x + y*width
 *    for global coordinate (x,y), and its ports sit where the mesh pod puts
 *    things, so that the cores' address map needs no translation:
 *
 *      y = 0                         I/O (host) links, io_link_sif_*
 *      y = 2**y_subcord - 1          north vcache links, ver_link_sif_*[N]
 *      y = 2**y_subcord + i          tile row i, pod (0,1)
 *      y = 2*(2**y_subcord)          south vcache links, ver_link_sif_*[S]
 *
 *    with x = column in every row. The other rows are tied off. The cores
 *    are pod (0,1): pod_x = 0, pod_y = 1, as the cores need a pod above and
 *    below for the vcaches (bsg_manycore_eva_to_npa). The host must be at an
 *    x below num_tiles_x_p (not at pod_x = 1, as in the mesh machines): the
 *    crossbar maps a coordinate outside its box to another port.
 *
 *    The cores have no barrier network: barrier_data_i is 0, so a hardware
 *    barrier never completes.
 *
 *    This is a testbench model, not instantiated by any testbench yet.
 */

`include "bsg_manycore_defines.svh"

module bsg_manycore_top_crossbar
  import bsg_noc_pkg::*;
  import bsg_manycore_pkg::*;
  #(parameter `BSG_INV_PARAM(dmem_size_p)
    , parameter `BSG_INV_PARAM(icache_entries_p)
    , parameter `BSG_INV_PARAM(icache_tag_width_p)
    , parameter `BSG_INV_PARAM(icache_block_size_in_words_p)
    , parameter `BSG_INV_PARAM(icache_ways_p)

    , parameter `BSG_INV_PARAM(vcache_size_p)
    , parameter `BSG_INV_PARAM(vcache_block_size_in_words_p)
    , parameter `BSG_INV_PARAM(vcache_sets_p)
    , parameter `BSG_INV_PARAM(ipoly_hashing_p)

    , parameter `BSG_INV_PARAM(num_tiles_x_p)
    , parameter `BSG_INV_PARAM(num_tiles_y_p)

    , parameter `BSG_INV_PARAM(addr_width_p)
    , parameter `BSG_INV_PARAM(data_width_p)
    , parameter `BSG_INV_PARAM(x_cord_width_p)
    , parameter `BSG_INV_PARAM(y_cord_width_p)
    , parameter `BSG_INV_PARAM(pod_x_cord_width_p)
    , parameter `BSG_INV_PARAM(pod_y_cord_width_p)

    , parameter reset_depth_p = 3

    // FIFO elements of the ports that are not cores
    , parameter fwd_fifo_els_p = 2
    , parameter rev_fifo_els_p = 2

    , localparam x_subcord_width_lp = `BSG_SAFE_CLOG2(num_tiles_x_p)
    , y_subcord_width_lp = `BSG_SAFE_CLOG2(num_tiles_y_p)

    // the crossbar's box of coordinates
    , num_in_x_lp = num_tiles_x_p
    , num_in_y_lp = (2*(2**y_subcord_width_lp))+1
    , num_in_lp = (num_in_x_lp*num_in_y_lp)

    // the barrier directions the core's CSR has, as in bsg_manycore_tile_compute
    , barrier_dirs_lp = 7
    , barrier_lg_dirs_lp = `BSG_SAFE_CLOG2(barrier_dirs_lp+1)

    , io_row_lp = 0
    , north_row_lp = (2**y_subcord_width_lp)-1
    , tile_row_lp = (2**y_subcord_width_lp)
    , south_row_lp = 2*(2**y_subcord_width_lp)

    , link_sif_width_lp =
      `bsg_manycore_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
  )
  (
    input clk_i
    , input reset_i

    , input  [S:N][num_tiles_x_p-1:0][link_sif_width_lp-1:0] ver_link_sif_i
    , output [S:N][num_tiles_x_p-1:0][link_sif_width_lp-1:0] ver_link_sif_o

    , input  [num_tiles_x_p-1:0][link_sif_width_lp-1:0] io_link_sif_i
    , output [num_tiles_x_p-1:0][link_sif_width_lp-1:0] io_link_sif_o
  );

  // reset_r
  logic reset_r;
  bsg_dff_chain #(
    .width_p(1)
    ,.num_stages_p(reset_depth_p)
  ) dff_reset (
    .clk_i(clk_i)
    ,.data_i(reset_i)
    ,.data_o(reset_r)
  );


  // Crossbar Network
  // A port uses credits, with a three-element FIFO because a credit returns one
  // cycle late, where the mesh does: on both links of a vanilla core
  // (bsg_manycore_tile_compute), and on the responses of the host, whose
  // endpoint counts responses with credits (the I/O router in
  // bsg_nonsynth_manycore_testbench).
  localparam credit_fifo_els_lp = 3;

  typedef int fifo_els_arr_t[num_in_lp-1:0];

  function automatic bit is_core(int y);
    return (y >= tile_row_lp) && (y < tile_row_lp+num_tiles_y_p);
  endfunction

  function automatic bit uses_credits(int y, bit rev);
    return is_core(y) || (rev && (y == io_row_lp));
  endfunction

  function automatic logic [num_in_lp-1:0] get_use_credits(bit rev);
    logic [num_in_lp-1:0] retval;
    for (int i = 0; i < num_in_y_lp; i++) begin
      for (int j = 0; j < num_in_x_lp; j++) begin
        retval[(i*num_in_x_lp)+j] = uses_credits(i, rev);
      end
    end
    return retval;
  endfunction

  function automatic fifo_els_arr_t get_fifo_els(int els, bit rev);
    fifo_els_arr_t retval;
    for (int i = 0; i < num_in_y_lp; i++) begin
      for (int j = 0; j < num_in_x_lp; j++) begin
        retval[(i*num_in_x_lp)+j] = uses_credits(i, rev) ? credit_fifo_els_lp : els;
      end
    end
    return retval;
  endfunction

  `declare_bsg_manycore_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  bsg_manycore_link_sif_s [num_in_y_lp-1:0][num_in_x_lp-1:0] link_in;
  bsg_manycore_link_sif_s [num_in_y_lp-1:0][num_in_x_lp-1:0] link_out;

  bsg_manycore_crossbar #(
    .num_in_x_p(num_in_x_lp)
    ,.num_in_y_p(num_in_y_lp)

    ,.addr_width_p(addr_width_p)
    ,.data_width_p(data_width_p)
    ,.x_cord_width_p(x_cord_width_p)
    ,.y_cord_width_p(y_cord_width_p)

    ,.fwd_use_credits_p(get_use_credits(1'b0))
    ,.fwd_fifo_els_p(get_fifo_els(fwd_fifo_els_p, 1'b0))
    ,.rev_use_credits_p(get_use_credits(1'b1))
    ,.rev_fifo_els_p(get_fifo_els(rev_fifo_els_p, 1'b1))
  ) network (
    .clk_i(clk_i)
    ,.reset_i(reset_r)

    ,.links_sif_i(link_in)
    ,.links_sif_o(link_out)
  );


  // rows of the box
  for (genvar i = 0; i < num_in_y_lp; i++) begin: y
    for (genvar j = 0; j < num_in_x_lp; j++) begin: x
      if (i == io_row_lp) begin: io
        assign io_link_sif_o[j] = link_out[i][j];
        assign link_in[i][j] = io_link_sif_i[j];
      end
      else if (i == north_row_lp) begin: vn
        assign ver_link_sif_o[N][j] = link_out[i][j];
        assign link_in[i][j] = ver_link_sif_i[N][j];
      end
      else if (i == south_row_lp) begin: vs
        assign ver_link_sif_o[S][j] = link_out[i][j];
        assign link_in[i][j] = ver_link_sif_i[S][j];
      end
      else if (is_core(i)) begin: tile
        logic [barrier_dirs_lp-1:0] barrier_src_r_lo;
        logic [barrier_lg_dirs_lp-1:0] barrier_dest_r_lo;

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
          ,.hetero_type_p(0)
          ,.num_tiles_x_p(num_tiles_x_p)
          ,.num_tiles_y_p(num_tiles_y_p)
          // one vcache row on each side, at y = 2**y_subcord - 1 and 2*(2**y_subcord)
          ,.num_vcache_rows_p(1)
          ,.vcache_block_size_in_words_p(vcache_block_size_in_words_p)
          ,.vcache_sets_p(vcache_sets_p)
          ,.fwd_fifo_els_p(credit_fifo_els_lp)
          ,.rev_fifo_els_p(credit_fifo_els_lp)
          ,.barrier_dirs_p(barrier_dirs_lp)
          ,.ipoly_hashing_p(ipoly_hashing_p)
        ) proc (
          .clk_i(clk_i)
          ,.reset_i(reset_r)

          ,.link_sif_i(link_out[i][j])
          ,.link_sif_o(link_in[i][j])

          ,.barrier_data_i(1'b0)
          ,.barrier_data_o()
          ,.barrier_src_r_o(barrier_src_r_lo)
          ,.barrier_dest_r_o(barrier_dest_r_lo)

          ,.pod_x_i(pod_x_cord_width_p'(0))
          ,.pod_y_i(pod_y_cord_width_p'(1))

          ,.my_x_i(x_subcord_width_lp'(j))
          ,.my_y_i(y_subcord_width_lp'(i-tile_row_lp))
`ifdef BSG_VERILATOR_PROFILE_PORTS
          ,.profiler_global_ctr_i($root.`HOST_MODULE_PATH.global_ctr[31:0])
          ,.profiler_print_stat_v_i($root.`HOST_MODULE_PATH.print_stat_v)
          ,.profiler_print_stat_tag_i($root.`HOST_MODULE_PATH.print_stat_tag)
          ,.profiler_trace_en_i($root.`HOST_MODULE_PATH.trace_en)
`endif
        );
      end
      else begin: unused
        bsg_manycore_link_sif_tieoff #(
          .addr_width_p(addr_width_p)
          ,.data_width_p(data_width_p)
          ,.x_cord_width_p(x_cord_width_p)
          ,.y_cord_width_p(y_cord_width_p)
        ) tieoff (
          .clk_i(clk_i)
          ,.reset_i(reset_r)
          ,.link_sif_i(link_out[i][j])
          ,.link_sif_o(link_in[i][j])
        );
      end
    end
  end


  // synopsys translate_off
  initial begin
    assert (x_cord_width_p == pod_x_cord_width_p + x_subcord_width_lp)
      else $error("[BSG_ERROR] x_cord_width_p must be pod_x_cord_width_p + clog2(num_tiles_x_p).");
    assert (y_cord_width_p == pod_y_cord_width_p + y_subcord_width_lp)
      else $error("[BSG_ERROR] y_cord_width_p must be pod_y_cord_width_p + clog2(num_tiles_y_p).");
    assert (pod_y_cord_width_p >= 2)
      else $error("[BSG_ERROR] pod_y_cord_width_p must be at least 2, for the south vcaches at pod_y = 2.");
    assert (x_cord_width_p == y_cord_width_p)
      else $error("[BSG_ERROR] Manycore links need x_cord_width_p == y_cord_width_p (%0d != %0d).",
        x_cord_width_p, y_cord_width_p);
  end
  // synopsys translate_on

endmodule

`BSG_ABSTRACT_MODULE(bsg_manycore_top_crossbar)
