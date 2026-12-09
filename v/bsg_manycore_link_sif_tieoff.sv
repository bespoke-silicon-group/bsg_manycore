/**
 *    bsg_manycore_link_sif_tieoff.sv
 *
 *    This is used to tie off manycore links on the edge.
 *    If the tied off link receives a packet (request or return), it prints an error.
 *    Set row_link_p for a W, E or ruche X link (bsg_manycore_row_link_sif_s).
 */

`include "bsg_manycore_defines.svh"

module bsg_manycore_link_sif_tieoff
  import bsg_manycore_pkg::*;
  #(`BSG_INV_PARAM(addr_width_p )
    , `BSG_INV_PARAM(data_width_p )
    , `BSG_INV_PARAM(x_cord_width_p )
    , `BSG_INV_PARAM(y_cord_width_p )
    , parameter bit row_link_p = 0
    , localparam link_sif_width_lp = row_link_p
      ? `bsg_manycore_row_link_sif_width(addr_width_p, data_width_p, x_cord_width_p, y_cord_width_p)
      : `bsg_manycore_link_sif_width(addr_width_p, data_width_p, x_cord_width_p, y_cord_width_p)
  )
  (
    // debug only
    input clk_i
    , input reset_i

    , input [link_sif_width_lp-1:0] link_sif_i
    , output [link_sif_width_lp-1:0] link_sif_o
  );

  `declare_bsg_manycore_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  `declare_bsg_manycore_row_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  `declare_bsg_manycore_packet_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);

  assign link_sif_o = '0;

  // A request on a link leaves out one coordinate, which depends on the side of the
  // tie-off (bsg_manycore_defines.svh), so an errant request is printed as raw bits.
  logic fwd_v, rev_v;
  logic [`bsg_manycore_link_fwd_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)-1:0] fwd_data;
  bsg_manycore_return_packet_s rev_packet;

  if (row_link_p) begin: row
    bsg_manycore_row_link_sif_s link_sif_in;
    assign link_sif_in = link_sif_i;
    assign fwd_v = link_sif_in.fwd.v;
    assign fwd_data = link_sif_in.fwd.data;
    assign rev_v = link_sif_in.rev.v;
    // a response on a row link leaves out y_cord; print it as 0
    assign rev_packet = `bsg_manycore_row_link_rev_unpack(link_sif_in.rev.data, y_cord_width_p'(0), x_cord_width_p, y_cord_width_p);
  end
  else begin: col
    bsg_manycore_link_sif_s link_sif_in;
    assign link_sif_in = link_sif_i;
    assign fwd_v = link_sif_in.fwd.v;
    assign fwd_data = link_sif_in.fwd.data;
    assign rev_v = link_sif_in.rev.v;
    assign rev_packet = link_sif_in.rev.data;
  end

  // synopsys translate_off
  always_ff @ (negedge clk_i) begin
    if (~reset_i) begin
      // handle errant fwd packet
      assert (~fwd_v) else
        $error("[BSG_ERROR] Errant fwd packet detected: data=%h.", fwd_data);

      // handle errant rev packet
      if (row_link_p)
        assert (~rev_v) else
          $error("[BSG_ERROR] Errant rev packet detected: dest_x=%0d.", rev_packet.x_cord);
      else
        assert (~rev_v) else
          $error("[BSG_ERROR] Errant rev packet detected: dest_x=%0d, dest_y=%0d.",
            rev_packet.x_cord, rev_packet.y_cord);
    end
  end
  // synopsys translate_on

endmodule

`BSG_ABSTRACT_MODULE(bsg_manycore_link_sif_tieoff)
