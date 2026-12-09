/**
 *  bsg_manycore_mesh_node.sv
 *
 *  The fwd and rev routers of a node. Links leave out coordinates that the node
 *  receiving them knows (bsg_manycore_defines.svh):
 *  - this node's y goes back into every request from a row link (W, E, ruche X,
 *    and the proc link from the endpoint), and into every response from a W, E or
 *    ruche X link;
 *  - this node's x goes back into every request from a column link (N, S, ruche Y);
 *  and they are left out of what the node sends. The proc link to the endpoint is a
 *  column link for requests. Inside, the routers carry whole packets.
 *
 *  The W, E and ruche X links are row links (bsg_manycore_row_link_sif_s); the
 *  others, and the proc link, are bsg_manycore_link_sif_s.
 *
 *  In simulation, a request or response whose left-out coordinate differs from
 *  this node's is reported as an error: it would arrive with the wrong coordinate.
 */

`include "bsg_manycore_defines.svh"

module bsg_manycore_mesh_node
  import bsg_manycore_pkg::*;
  import bsg_noc_pkg::*; // {P=0, W, E, N, S}
  import bsg_mesh_router_pkg::*; // {RW=5, RE=6, RN=7, RS=8}
  #(`BSG_INV_PARAM(x_cord_width_p)
    , `BSG_INV_PARAM(y_cord_width_p)
    , `BSG_INV_PARAM(data_width_p)
    , `BSG_INV_PARAM(addr_width_p)

    , dims_p=2
    , localparam dirs_lp=(dims_p*2)+1

    , parameter ruche_factor_X_p=0
    , ruche_factor_Y_p=0

    , stub_p            = {(dirs_lp-1){1'b0}} // {s,n,e,w}
    , repeater_output_p = {(dirs_lp-1){1'b0}} // {s,n,e,w}

    // bit vector to choose which direction in the router to use credit interface.
    , fwd_use_credits_p = {dirs_lp{1'b0}}
    , rev_use_credits_p = {dirs_lp{1'b0}}

    // number of elements in the input FIFO for each direction.
    , parameter int fwd_fifo_els_p[dirs_lp-1:0] = '{2,2,2,2,2}
    , parameter int rev_fifo_els_p[dirs_lp-1:0] = '{2,2,2,2,2}

    , debug_p = 0

    , localparam packet_width_lp =
      `bsg_manycore_packet_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
    , return_packet_width_lp =
      `bsg_manycore_return_packet_width(x_cord_width_p,y_cord_width_p,data_width_p)
    , bsg_manycore_link_sif_width_lp =
      `bsg_manycore_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
    , bsg_manycore_row_link_sif_width_lp =
      `bsg_manycore_row_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)

    // row links: {W, E}, then {RW, RE} when dims_p > 2
    , row_links_lp = (dims_p > 2) ? 4 : 2
    // column links: {N, S}, then {RN, RS} when dims_p > 3
    , col_links_lp = (dims_p > 3) ? 4 : 2
  )
  ( 
    input clk_i
    , input reset_i

    // row links, [0]=W, [1]=E, [2]=RW, [3]=RE
    , input  [row_links_lp-1:0][bsg_manycore_row_link_sif_width_lp-1:0] row_links_sif_i
    , output [row_links_lp-1:0][bsg_manycore_row_link_sif_width_lp-1:0] row_links_sif_o

    // column links, [0]=N, [1]=S, [2]=RN, [3]=RS
    , input  [col_links_lp-1:0][bsg_manycore_link_sif_width_lp-1:0] col_links_sif_i
    , output [col_links_lp-1:0][bsg_manycore_link_sif_width_lp-1:0] col_links_sif_o

    // proc links
    , input  [bsg_manycore_link_sif_width_lp-1:0] proc_link_sif_i
    , output [bsg_manycore_link_sif_width_lp-1:0] proc_link_sif_o

    // tile coordinates (relative to entire array of pods)
    , input  [x_cord_width_p-1:0] global_x_i
    , input  [y_cord_width_p-1:0] global_y_i
  );


  // cast link_sif
  `declare_bsg_manycore_link_sif_s(addr_width_p, data_width_p,x_cord_width_p,y_cord_width_p);
  `declare_bsg_manycore_row_link_sif_s(addr_width_p, data_width_p,x_cord_width_p,y_cord_width_p);

  bsg_manycore_row_link_sif_s [row_links_lp-1:0] row_links_sif_in, row_links_sif_out;
  assign row_links_sif_in = row_links_sif_i;
  assign row_links_sif_o  = row_links_sif_out;

  bsg_manycore_link_sif_s [col_links_lp-1:0] col_links_sif_in, col_links_sif_out;
  assign col_links_sif_in = col_links_sif_i;
  assign col_links_sif_o  = col_links_sif_out;

  bsg_manycore_link_sif_s proc_link_sif_in, proc_link_sif_out;
  assign proc_link_sif_in = proc_link_sif_i;
  assign proc_link_sif_o  = proc_link_sif_out;




  // FWD router, on whole packets
  `declare_bsg_ready_and_link_sif_s(packet_width_lp, bsg_manycore_router_fwd_link_sif_s);
  bsg_manycore_router_fwd_link_sif_s [dirs_lp-1:0] link_fwd_sif_li, link_fwd_sif_lo;

  bsg_mesh_router_buffered #(
    .width_p(packet_width_lp)
    ,.dims_p(dims_p)
    ,.x_cord_width_p(x_cord_width_p)
    ,.y_cord_width_p(y_cord_width_p)
    ,.debug_p(debug_p)
    ,.stub_p({stub_p, 1'b0})
    ,.XY_order_p(1)
    ,.repeater_output_p({repeater_output_p,1'b0})
    ,.use_credits_p(fwd_use_credits_p)
    ,.fifo_els_p(fwd_fifo_els_p)
    ,.ruche_factor_X_p(ruche_factor_X_p)
    ,.ruche_factor_Y_p(ruche_factor_Y_p)
  ) fwd (
    .clk_i(clk_i)
    ,.reset_i(reset_i)

    ,.link_i(link_fwd_sif_li)
    ,.link_o(link_fwd_sif_lo)

    ,.my_x_i(global_x_i)
    ,.my_y_i(global_y_i)
   );

 


 
  // REV router
  bsg_manycore_rev_link_sif_s [dirs_lp-1:0] link_rev_sif_li, link_rev_sif_lo;

  bsg_mesh_router_buffered #(
    .width_p(return_packet_width_lp)
    ,.dims_p(dims_p)
    ,.x_cord_width_p(x_cord_width_p)
    ,.y_cord_width_p(y_cord_width_p)
    ,.debug_p(debug_p)
    ,.stub_p({stub_p, 1'b0})
    ,.XY_order_p(0)
    ,.repeater_output_p({repeater_output_p,1'b0})
    ,.use_credits_p(rev_use_credits_p)
    ,.fifo_els_p(rev_fifo_els_p)
    ,.ruche_factor_X_p(ruche_factor_X_p)
    ,.ruche_factor_Y_p(ruche_factor_Y_p)
  ) rev (
    .clk_i(clk_i)
    ,.reset_i(reset_i)

    ,.link_i(link_rev_sif_li)
    ,.link_o(link_rev_sif_lo)

    ,.my_x_i(global_x_i)
    ,.my_y_i(global_y_i)
   );

  
  // make connection
  //
  // Y ruche across pod rows (future work):
  // With T = num_tiles_y_p (a power of two) and V = num_vcache_rows_p, pod row
  // k's tiles sit at Y coordinates {2k, T-V..T-1} (north vcaches),
  // {2k+1, 0..T-1} (compute) and {2k+2, 0..V-1} (south vcaches). The
  // G = T-2V coordinates {2k+2, V..T-V-1} between pod rows have no tile, but
  // the Y ruche links join the physically adjacent rows on either side, while
  // bsg_mesh_router counts the gap as G extra rows. Only some
  // (V, ruche_factor_Y_p) combinations route correctly despite this; see the
  // check in bsg_manycore_pod_array.
  //
  // To lift that restriction without changing bsg_mesh_router, translate Y
  // coordinates to physical rows at this P port, so the routers see a
  // contiguous column:
  //   phys(y) = y - G*((y / 2T) + ((y % 2T) >= T-V))
  //   - Drive my_y_i of both routers with phys(global_y_i).
  //   - Rewrite the destination Y of packets from the proc link (fwd and
  //     rev) to phys(dest). The routers read it at
  //     [x_cord_width_p+:y_cord_width_p]; source Y fields stay logical.
  //   - Set the destination Y of packets to the proc link back to
  //     global_y_i; bsg_manycore_endpoint_standard asserts that returned
  //     packets carry its own coordinates.
  // Gap coordinates map to the row after the gap, so the host I/O row (the
  // first gap coordinate after the last pod row) stays one row past the south
  // vcaches. Every router a packet crosses in Y must translate the same way;
  // tiles, vcaches and the Y ruche I/O router all use this module, but check
  // any other router before relying on it. This costs one translator per
  // network per node, less than translating at every router input. Packets in
  // flight then carry physical Y in traces and tieoff error messages. A packet
  // sent to an unused gap coordinate would reach the next pod row's first
  // vcache row instead of erroring, so also assert that injected
  // destinations are not gap coordinates other than the host row.
  //
  // P: the proc link from the endpoint is a row link, the one to it a column link.
  assign link_fwd_sif_li[P].v = proc_link_sif_in.fwd.v;
  assign link_fwd_sif_li[P].ready_and_rev = proc_link_sif_in.fwd.ready_and_rev;
  assign link_fwd_sif_li[P].data =
    `bsg_manycore_row_link_fwd_unpack(proc_link_sif_in.fwd.data, global_y_i, x_cord_width_p, y_cord_width_p);
  assign link_rev_sif_li[P] = proc_link_sif_in.rev;

  assign proc_link_sif_out.fwd.v = link_fwd_sif_lo[P].v;
  assign proc_link_sif_out.fwd.ready_and_rev = link_fwd_sif_lo[P].ready_and_rev;
  assign proc_link_sif_out.fwd.data =
    `bsg_manycore_col_link_fwd_pack(link_fwd_sif_lo[P].data, x_cord_width_p, y_cord_width_p);
  assign proc_link_sif_out.rev = link_rev_sif_lo[P];

  // directions in bsg_noc_pkg and bsg_mesh_router_pkg: W, E and ruche X are row links.
  function automatic bit row_link(int k);
    return (k == W) || (k == E) || (k == RW) || (k == RE);
  endfunction

  // row links: requests leave out src_y, responses y
  for (genvar i = 0; i < row_links_lp; i++) begin: row
    localparam k = (i < 2) ? (W+i) : (RW+i-2);

    assign link_fwd_sif_li[k].v = row_links_sif_in[i].fwd.v;
    assign link_fwd_sif_li[k].ready_and_rev = row_links_sif_in[i].fwd.ready_and_rev;
    assign link_fwd_sif_li[k].data =
      `bsg_manycore_row_link_fwd_unpack(row_links_sif_in[i].fwd.data, global_y_i, x_cord_width_p, y_cord_width_p);
    assign row_links_sif_out[i].fwd.v = link_fwd_sif_lo[k].v;
    assign row_links_sif_out[i].fwd.ready_and_rev = link_fwd_sif_lo[k].ready_and_rev;
    assign row_links_sif_out[i].fwd.data =
      `bsg_manycore_row_link_fwd_pack(link_fwd_sif_lo[k].data, x_cord_width_p, y_cord_width_p);

    assign link_rev_sif_li[k].v = row_links_sif_in[i].rev.v;
    assign link_rev_sif_li[k].ready_and_rev = row_links_sif_in[i].rev.ready_and_rev;
    assign link_rev_sif_li[k].data =
      `bsg_manycore_row_link_rev_unpack(row_links_sif_in[i].rev.data, global_y_i, x_cord_width_p, y_cord_width_p);
    assign row_links_sif_out[i].rev.v = link_rev_sif_lo[k].v;
    assign row_links_sif_out[i].rev.ready_and_rev = link_rev_sif_lo[k].ready_and_rev;
    assign row_links_sif_out[i].rev.data =
      `bsg_manycore_row_link_rev_pack(link_rev_sif_lo[k].data, x_cord_width_p, y_cord_width_p);
  end

  // column links: requests leave out x, responses keep every field
  for (genvar i = 0; i < col_links_lp; i++) begin: col
    localparam k = (i < 2) ? (N+i) : (RN+i-2);

    assign link_fwd_sif_li[k].v = col_links_sif_in[i].fwd.v;
    assign link_fwd_sif_li[k].ready_and_rev = col_links_sif_in[i].fwd.ready_and_rev;
    assign link_fwd_sif_li[k].data =
      `bsg_manycore_col_link_fwd_unpack(col_links_sif_in[i].fwd.data, global_x_i, x_cord_width_p, y_cord_width_p);
    assign col_links_sif_out[i].fwd.v = link_fwd_sif_lo[k].v;
    assign col_links_sif_out[i].fwd.ready_and_rev = link_fwd_sif_lo[k].ready_and_rev;
    assign col_links_sif_out[i].fwd.data =
      `bsg_manycore_col_link_fwd_pack(link_fwd_sif_lo[k].data, x_cord_width_p, y_cord_width_p);

    assign link_rev_sif_li[k] = col_links_sif_in[i].rev;
    assign col_links_sif_out[i].rev = link_rev_sif_lo[k];
  end


  // synopsys translate_off
  initial begin
    assert (x_cord_width_p == y_cord_width_p)
      else $error("[BSG_ERROR] Manycore links need x_cord_width_p == y_cord_width_p (%0d != %0d).",
        x_cord_width_p, y_cord_width_p);
    assert (dims_p >= 2)
      else $error("[BSG_ERROR] bsg_manycore_mesh_node needs dims_p >= 2, not %0d.", dims_p);
  end

  `declare_bsg_manycore_packet_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  for (genvar k = 0; k < dirs_lp; k++) begin: check
    bsg_manycore_packet_s fwd_packet;
    assign fwd_packet = link_fwd_sif_lo[k].data;

    always_ff @ (negedge clk_i) begin
      if (~reset_i & link_fwd_sif_lo[k].v) begin
        if ((k != P) && row_link(k))
          assert (fwd_packet.src_y_cord == global_y_i)
            else $error("[BSG_ERROR] Router (%0d,%0d) would leave out src_y=%0d on row link %0d: src_x=%0d, dest_x=%0d, dest_y=%0d.",
              global_x_i, global_y_i, fwd_packet.src_y_cord, k,
              fwd_packet.src_x_cord, fwd_packet.x_cord, fwd_packet.y_cord);
        else
          assert (fwd_packet.x_cord == global_x_i)
            else $error("[BSG_ERROR] Router (%0d,%0d) would leave out dest_x=%0d on column link %0d: src_x=%0d, src_y=%0d, dest_y=%0d.",
              global_x_i, global_y_i, fwd_packet.x_cord, k,
              fwd_packet.src_x_cord, fwd_packet.src_y_cord, fwd_packet.y_cord);
      end
    end

    if ((k != P) && row_link(k)) begin: row_rev
      bsg_manycore_return_packet_s rev_packet;
      assign rev_packet = link_rev_sif_lo[k].data;

      always_ff @ (negedge clk_i) begin
        if (~reset_i & link_rev_sif_lo[k].v)
          assert (rev_packet.y_cord == global_y_i)
            else $error("[BSG_ERROR] Router (%0d,%0d) would leave out dest_y=%0d of a response on row link %0d: dest_x=%0d.",
              global_x_i, global_y_i, rev_packet.y_cord, k, rev_packet.x_cord);
      end
    end
  end
  // synopsys translate_on

endmodule

`BSG_ABSTRACT_MODULE(bsg_manycore_mesh_node)

