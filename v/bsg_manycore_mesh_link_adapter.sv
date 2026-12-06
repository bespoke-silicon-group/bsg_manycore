/**
 *    bsg_manycore_mesh_link_adapter.sv
 *
 *    Connects one router port to a mesh link, the narrower link between nodes.
 *
 *    Requests are routed X then Y. A request on a horizontal link is still in its
 *    source row, so its src_y equals this node's y. A request on a vertical link is
 *    already in its destination column, so its destination x equals this node's x.
 *    The mesh link drops that coordinate from requests going to the neighbor, and
 *    puts this node's own coordinate back into requests coming from it.
 *    Responses keep every field, so both kinds of mesh link have the same width.
 *
 *    In simulation, a request whose dropped coordinate differs from this node's own
 *    is reported as an error: it would arrive with the wrong coordinate.
 */

`include "bsg_manycore_defines.svh"

module bsg_manycore_mesh_link_adapter
  import bsg_manycore_pkg::*;
  #(`BSG_INV_PARAM(addr_width_p)
    , `BSG_INV_PARAM(data_width_p)
    , `BSG_INV_PARAM(x_cord_width_p)
    , `BSG_INV_PARAM(y_cord_width_p)

    // 1: a horizontal link, which drops src_y. 0: a vertical link, which drops the destination x.
    , `BSG_INV_PARAM(bit hor_not_ver_p)

    , localparam cord_width_lp = hor_not_ver_p ? y_cord_width_p : x_cord_width_p
    , packet_width_lp =
      `bsg_manycore_packet_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
    , link_sif_width_lp =
      `bsg_manycore_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
    , mesh_link_sif_width_lp =
      `bsg_manycore_mesh_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)

    // Position of the dropped field in the request packet {..., src_y, src_x, y, x}.
    , drop_lsb_lp = hor_not_ver_p ? ((2*x_cord_width_p)+y_cord_width_p) : 0
  )
  (
    // for the simulation check only
    input clk_i
    , input reset_i

    // this node's y (horizontal link) or x (vertical link)
    , input [cord_width_lp-1:0] my_cord_i

    // router side
    , input  [link_sif_width_lp-1:0] link_i
    , output [link_sif_width_lp-1:0] link_o

    // neighbor side
    , input  [mesh_link_sif_width_lp-1:0] mesh_link_i
    , output [mesh_link_sif_width_lp-1:0] mesh_link_o
  );

  `declare_bsg_manycore_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  `declare_bsg_manycore_mesh_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);

  bsg_manycore_link_sif_s link_in, link_out;
  bsg_manycore_mesh_link_sif_s mesh_link_in, mesh_link_out;

  assign link_in = link_i;
  assign link_o = link_out;
  assign mesh_link_in = mesh_link_i;
  assign mesh_link_o = mesh_link_out;


  // to the neighbor: drop the coordinate
  assign mesh_link_out.fwd.v = link_in.fwd.v;
  assign mesh_link_out.fwd.ready_and_rev = link_in.fwd.ready_and_rev;
  assign mesh_link_out.rev = link_in.rev;

  // from the neighbor: restore it
  assign link_out.fwd.v = mesh_link_in.fwd.v;
  assign link_out.fwd.ready_and_rev = mesh_link_in.fwd.ready_and_rev;
  assign link_out.rev = mesh_link_in.rev;

  if (drop_lsb_lp == 0) begin: lsb
    assign mesh_link_out.fwd.data = link_in.fwd.data[packet_width_lp-1:cord_width_lp];
    assign link_out.fwd.data = {mesh_link_in.fwd.data, my_cord_i};
  end
  else begin: mid
    assign mesh_link_out.fwd.data = {
      link_in.fwd.data[packet_width_lp-1:drop_lsb_lp+cord_width_lp]
      , link_in.fwd.data[drop_lsb_lp-1:0]
    };
    assign link_out.fwd.data = {
      mesh_link_in.fwd.data[packet_width_lp-cord_width_lp-1:drop_lsb_lp]
      , my_cord_i
      , mesh_link_in.fwd.data[drop_lsb_lp-1:0]
    };
  end


  // synopsys translate_off
  initial begin
    assert (x_cord_width_p == y_cord_width_p)
      else $error("[BSG_ERROR] Mesh links need x_cord_width_p == y_cord_width_p (%0d != %0d).",
        x_cord_width_p, y_cord_width_p);
  end

  `declare_bsg_manycore_packet_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  bsg_manycore_packet_s fwd_packet;
  assign fwd_packet = link_in.fwd.data;
  wire [cord_width_lp-1:0] dropped_cord = link_in.fwd.data[drop_lsb_lp+:cord_width_lp];

  always_ff @ (negedge clk_i) begin
    if (~reset_i & link_in.fwd.v) begin
      assert (dropped_cord == my_cord_i)
        else $error("[BSG_ERROR] A %s mesh link would drop %s=%0d at %0d: src_x=%0d, src_y=%0d, dest_x=%0d, dest_y=%0d.",
          hor_not_ver_p ? "horizontal" : "vertical", hor_not_ver_p ? "src_y" : "dest_x",
          dropped_cord, my_cord_i,
          fwd_packet.src_x_cord, fwd_packet.src_y_cord, fwd_packet.x_cord, fwd_packet.y_cord);
    end
  end
  // synopsys translate_on

endmodule

`BSG_ABSTRACT_MODULE(bsg_manycore_mesh_link_adapter)
