/**
 *  bsg_manycore_mesh_node.sv
 *
 *  The fwd and rev routers of a node. A request on a link leaves out one
 *  coordinate (bsg_manycore_defines.svh): the router puts this node's y back into
 *  every request from a row link (W, E, ruche X, and the proc link from the
 *  endpoint) and this node's x into every request from a column link (N, S,
 *  ruche Y), and leaves them out of the requests it sends. The proc link to the
 *  endpoint is a column link. Inside, the routers carry whole packets.
 *
 *  In simulation, a request whose left-out coordinate differs from this node's
 *  is reported as an error: it would arrive with the wrong coordinate.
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
  )
  ( 
    input clk_i
    , input reset_i

    // input and output links
    , input  [dirs_lp-2:0][bsg_manycore_link_sif_width_lp-1:0] links_sif_i
    , output [dirs_lp-2:0][bsg_manycore_link_sif_width_lp-1:0] links_sif_o

    // proc links
    , input  [bsg_manycore_link_sif_width_lp-1:0] proc_link_sif_i
    , output [bsg_manycore_link_sif_width_lp-1:0] proc_link_sif_o

    // tile coordinates (relative to entire array of pods)
    , input  [x_cord_width_p-1:0] global_x_i
    , input  [y_cord_width_p-1:0] global_y_i
  );


  // cast link_sif
  `declare_bsg_manycore_link_sif_s(addr_width_p, data_width_p,x_cord_width_p,y_cord_width_p);

  bsg_manycore_link_sif_s [dirs_lp-2:0] links_sif_in, links_sif_out;
  assign links_sif_in = links_sif_i;
  assign links_sif_o  = links_sif_out;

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

  for (genvar k = 1; k < dirs_lp; k++) begin: dir
    assign link_fwd_sif_li[k].v = links_sif_in[k-1].fwd.v;
    assign link_fwd_sif_li[k].ready_and_rev = links_sif_in[k-1].fwd.ready_and_rev;
    assign links_sif_out[k-1].fwd.v = link_fwd_sif_lo[k].v;
    assign links_sif_out[k-1].fwd.ready_and_rev = link_fwd_sif_lo[k].ready_and_rev;

    if (row_link(k)) begin: row
      assign link_fwd_sif_li[k].data =
        `bsg_manycore_row_link_fwd_unpack(links_sif_in[k-1].fwd.data, global_y_i, x_cord_width_p, y_cord_width_p);
      assign links_sif_out[k-1].fwd.data =
        `bsg_manycore_row_link_fwd_pack(link_fwd_sif_lo[k].data, x_cord_width_p, y_cord_width_p);
    end
    else begin: col
      assign link_fwd_sif_li[k].data =
        `bsg_manycore_col_link_fwd_unpack(links_sif_in[k-1].fwd.data, global_x_i, x_cord_width_p, y_cord_width_p);
      assign links_sif_out[k-1].fwd.data =
        `bsg_manycore_col_link_fwd_pack(link_fwd_sif_lo[k].data, x_cord_width_p, y_cord_width_p);
    end

    assign link_rev_sif_li[k] = links_sif_in[k-1].rev;
    assign links_sif_out[k-1].rev = link_rev_sif_lo[k];
  end


  // synopsys translate_off
  initial begin
    assert (x_cord_width_p == y_cord_width_p)
      else $error("[BSG_ERROR] Manycore links need x_cord_width_p == y_cord_width_p (%0d != %0d).",
        x_cord_width_p, y_cord_width_p);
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
  end
  // synopsys translate_on

endmodule

`BSG_ABSTRACT_MODULE(bsg_manycore_mesh_node)

