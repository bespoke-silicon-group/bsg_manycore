/**
 *    bsg_manycore_endpoint.v
 *
 */

`include "bsg_manycore_defines.svh"

module bsg_manycore_endpoint
  import bsg_manycore_pkg::*;
  #(`BSG_INV_PARAM(x_cord_width_p )
    , `BSG_INV_PARAM(y_cord_width_p )
    , `BSG_INV_PARAM(fifo_els_p )
    , `BSG_INV_PARAM(data_width_p )
    , `BSG_INV_PARAM(addr_width_p )
    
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

    // this endpoint's coordinates: x is the x_cord of every request it receives,
    // which the link leaves out; y is checked against the requests (simulation only)
    , input [x_cord_width_p-1:0] global_x_i
    , input [y_cord_width_p-1:0] global_y_i

    // mesh network
    , input  [bsg_manycore_link_sif_width_lp-1:0] link_sif_i
    , output [bsg_manycore_link_sif_width_lp-1:0] link_sif_o

    // incoming request
    , output [packet_width_lp-1:0]          packet_o
    , output                                packet_v_o
    , input                                 packet_yumi_i

    // outgoing response
    , input  [return_packet_width_lp-1:0]   return_packet_i
    , input                                 return_packet_v_i
    , output                                return_packet_credit_or_ready_o

    // outgoing request
    , input  [packet_width_lp-1:0]          packet_i
    , input                                 packet_v_i
    , output                                packet_credit_or_ready_o

    // incoming response
    , output [return_packet_width_lp-1:0]   return_packet_o
    , output                                return_packet_v_o
    , input                                 return_packet_yumi_i
    , output                                return_packet_fifo_full_o

  );

  `declare_bsg_manycore_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);

  // typecast
  bsg_manycore_link_sif_s link_sif_in, link_sif_out;
  assign link_sif_in = link_sif_i;
  assign link_sif_o = link_sif_out;

  // The endpoint must be connected to a router's P port (bsg_manycore_defines.svh).
  // The link from the router is a column link: an incoming request has no
  // x_cord, and the endpoint puts its own x back, as the request is in its
  // column. The link to the router is a row link: an outgoing request leaves
  // out src_y_cord, and the router puts its own y back.
  wire [packet_width_lp-1:0] packet_li =
    `bsg_manycore_col_link_fwd_unpack(link_sif_in.fwd.data, global_x_i, x_cord_width_p, y_cord_width_p);

   // ----------------------------------------------------------------------------------------
   // Handle incoming request packets
   // ----------------------------------------------------------------------------------------
   //
   // buffer incoming non-return data
   // we should buffer this incoming request because the local memory might
   // not be able to handle the read/write request
   bsg_fifo_1r1w_small #(
    .width_p(packet_width_lp)
    ,.els_p (fifo_els_p)
   ) fifo
     ( .clk_i(clk_i)
      ,.reset_i(reset_i)

      ,.v_i           (link_sif_in.fwd.v)
      ,.data_i        (packet_li)
      ,.ready_param_o (link_sif_out.fwd.ready_and_rev)


      ,.v_o           (packet_v_o    )
      ,.data_o        (packet_o )
      ,.yumi_i        (packet_yumi_i )
      );

   // ----------------------------------------------------------------------------------------
   // Handle outgoing response
   // ----------------------------------------------------------------------------------------
   assign link_sif_out.rev.v             = return_packet_v_i;
   assign link_sif_out.rev.data          = return_packet_i;
   assign return_packet_credit_or_ready_o          = link_sif_in.rev.ready_and_rev ;

   // ----------------------------------------------------------------------------------------
   // Handle outgoing request packets
   // ----------------------------------------------------------------------------------------
   assign link_sif_out.fwd.v     = packet_v_i;
   assign link_sif_out.fwd.data  = `bsg_manycore_row_link_fwd_pack(packet_i, x_cord_width_p, y_cord_width_p);
   assign packet_credit_or_ready_o         = link_sif_in.fwd.ready_and_rev;

   // ----------------------------------------------------------------------------------------
   // Handle incoming credit packets
   // ----------------------------------------------------------------------------------------

   // We buffer the returned packet
   logic returned_fifo_ready;

   bsg_two_fifo #(
    .width_p(return_packet_width_lp)
    ,.allow_enq_deq_on_full_p(1)
   ) returned_fifo
       (.clk_i(clk_i)
        ,.reset_i(reset_i)

        ,.v_i           (link_sif_in.rev.v)
        ,.data_i        (link_sif_in.rev.data)
        ,.ready_param_o (returned_fifo_ready)

        ,.v_o           (return_packet_v_o)
        ,.data_o        (return_packet_o)
        ,.yumi_i        (return_packet_yumi_i)
        );

   assign return_packet_fifo_full_o = ~returned_fifo_ready;


   // We should always receive the returned packet
   assign link_sif_out.rev.ready_and_rev = 1'b1;


  // synopsys translate_off

  initial begin
    assert (x_cord_width_p == y_cord_width_p)
      else $error("[BSG_ERROR] Manycore links need x_cord_width_p == y_cord_width_p (%0d != %0d).",
        x_cord_width_p, y_cord_width_p);
  end

  // A request reaches this endpoint only in its row. An outgoing request leaves
  // out src_y_cord, and the router puts its own y, which is this endpoint's,
  // in its place, so a different src_y_cord would be lost.
  `declare_bsg_manycore_packet_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  bsg_manycore_packet_s packet_in_check, packet_out_check;
  assign packet_in_check = packet_li;
  assign packet_out_check = packet_i;

  always_ff @ (negedge clk_i) begin

    if (~reset_i & ~returned_fifo_ready)
      assert(return_packet_yumi_i) else
        $error("[BSG_ERROR] return fifo has to be dequeued, when it's full.");

    if (~reset_i & link_sif_in.fwd.v)
      assert(packet_in_check.y_cord == global_y_i) else
        $error("[BSG_ERROR] %m: a request for y=%0d arrived at an endpoint at y=%0d.",
          packet_in_check.y_cord, global_y_i);

    if (~reset_i & packet_v_i)
      assert(packet_out_check.src_y_cord == global_y_i) else
        $error("[BSG_ERROR] %m: an outgoing request has src_y_cord=%0d, which the link replaces with the endpoint's y=%0d.",
          packet_out_check.src_y_cord, global_y_i);

  end

  // synopsys translate_on


endmodule

`BSG_ABSTRACT_MODULE(bsg_manycore_endpoint)


