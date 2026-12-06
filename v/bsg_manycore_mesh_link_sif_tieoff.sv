/**
 *    bsg_manycore_mesh_link_sif_tieoff.sv
 *
 *    Ties off a mesh link on the edge of the array.
 *    If the tied off link receives a packet (request or response), it prints an error.
 *
 */

`include "bsg_manycore_defines.svh"

module bsg_manycore_mesh_link_sif_tieoff
  import bsg_manycore_pkg::*;
  #(`BSG_INV_PARAM(addr_width_p)
    , `BSG_INV_PARAM(data_width_p)
    , `BSG_INV_PARAM(x_cord_width_p)
    , `BSG_INV_PARAM(y_cord_width_p)
    , localparam manycore_link_sif_width_lp =
      `bsg_manycore_mesh_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
  )
  (
    // debug only
    input clk_i
    , input reset_i

    , input  [manycore_link_sif_width_lp-1:0] link_sif_i
    , output [manycore_link_sif_width_lp-1:0] link_sif_o
  );

  `declare_bsg_manycore_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  bsg_manycore_mesh_link_sif_s link_sif_in;
  assign link_sif_in = link_sif_i;
  assign link_sif_o = '0;

  `declare_bsg_manycore_packet_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  bsg_manycore_return_packet_s rev_packet;
  assign rev_packet = link_sif_in.rev.data;

  // synopsys translate_off
  always_ff @ (negedge clk_i) begin
    if (~reset_i) begin
      // A request on a mesh link lacks one coordinate, so print its raw bits.
      assert (~link_sif_in.fwd.v) else
        $error("[BSG_ERROR] Errant fwd packet detected: data=%h.", link_sif_in.fwd.data);

      assert (~link_sif_in.rev.v) else
        $error("[BSG_ERROR] Errant rev packet detected: dest_x=%0d, dest_y=%0d.",
          rev_packet.x_cord, rev_packet.y_cord);
    end
  end
  // synopsys translate_on

endmodule

`BSG_ABSTRACT_MODULE(bsg_manycore_mesh_link_sif_tieoff)
