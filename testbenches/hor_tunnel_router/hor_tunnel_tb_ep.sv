// Behavioural endpoint: sends one request to every other endpoint (random order,
// random gaps), answers every request it receives, applies random backpressure,
// and checks coordinates and payload tags on everything it receives.
`include "bsg_manycore_defines.svh"

module hor_tunnel_tb_ep
  import bsg_manycore_pkg::*;
  import hor_tunnel_tb_pkg::*;
  #(parameter x_cord_width_p = 7
    , parameter y_cord_width_p = 7
    , parameter addr_width_p = 28
    , parameter data_width_p = 32
    , parameter my_id_p = 0
    , localparam link_sif_width_lp =
      `bsg_manycore_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
  )
  (input clk_i
   , input reset_i
   , input  [link_sif_width_lp-1:0] link_sif_i
   , output [link_sif_width_lp-1:0] link_sif_o
   , output logic done_o
   , output int req_rcvd_o
   , output int err_o
  );

  `declare_bsg_manycore_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  `declare_bsg_manycore_packet_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);

  localparam int my_x_lp = ep_x(my_id_p);
  localparam int my_y_lp = ep_y(my_id_p);

  bsg_manycore_link_sif_s link_in, link_out;
  assign link_in = link_sif_i;
  assign link_sif_o = link_out;

  int req_q[$];
  bsg_manycore_return_packet_s resp_q[$];
  bit pending [NUM_EP];
  int resp_rcvd, req_rcvd, errs;

  logic fwd_v_r, rev_v_r, fwd_rdy_r, rev_rdy_r;
  bsg_manycore_packet_s fwd_pkt_r;
  bsg_manycore_return_packet_s rev_pkt_r;

  assign link_out.fwd.v             = fwd_v_r;
  assign link_out.fwd.data          = fwd_pkt_r;
  assign link_out.fwd.ready_and_rev = fwd_rdy_r;
  assign link_out.rev.v             = rev_v_r;
  assign link_out.rev.data          = rev_pkt_r;
  assign link_out.rev.ready_and_rev = rev_rdy_r;

  assign done_o     = (resp_rcvd == NUM_EP-1) && (req_q.size() == 0) && !fwd_v_r;
  assign req_rcvd_o = req_rcvd;
  assign err_o      = errs;

  initial begin
    for (int i = 0; i < NUM_EP; i++) if (i != my_id_p) req_q.push_back(i);
    req_q.shuffle();
    resp_rcvd = 0; req_rcvd = 0; errs = 0;
  end

  always @(posedge clk_i) begin
    if (reset_i) begin
      fwd_v_r <= 1'b0; rev_v_r <= 1'b0; fwd_rdy_r <= 1'b0; rev_rdy_r <= 1'b0;
    end
    else begin : run
      bsg_manycore_packet_s p;
      bsg_manycore_return_packet_s r;
      int s, d;

      // send a request
      if (!fwd_v_r || link_in.fwd.ready_and_rev) begin
        if (req_q.size() > 0 && ($urandom % 3 == 0)) begin
          d = req_q.pop_front();
          p = '0;
          p.addr       = addr_width_p'(d);
          p.op_v2      = e_remote_load;
          p.payload    = {16'(my_id_p), 16'(d)};
          p.src_x_cord = x_cord_width_p'(my_x_lp);
          p.src_y_cord = y_cord_width_p'(my_y_lp);
          p.x_cord     = x_cord_width_p'(ep_x(d));
          p.y_cord     = y_cord_width_p'(ep_y(d));
          fwd_pkt_r <= p;
          fwd_v_r   <= 1'b1;
          pending[d] = 1'b1;
        end
        else fwd_v_r <= 1'b0;
      end

      // receive a request, queue the response
      if (link_in.fwd.v & fwd_rdy_r) begin
        p = link_in.fwd.data;
        s = int'(p.payload[31:16]);
        d = int'(p.payload[15:0]);
        if (p.x_cord != my_x_lp || p.y_cord != my_y_lp || d != my_id_p
            || s >= NUM_EP || p.src_x_cord != ep_x(s) || p.src_y_cord != ep_y(s)) begin
          $error("ep %0d (%0d,%0d): bad request dest=(%0d,%0d) src=(%0d,%0d) tag=%0d->%0d",
                 my_id_p, my_x_lp, my_y_lp, p.x_cord, p.y_cord, p.src_x_cord, p.src_y_cord, s, d);
          errs++;
        end
        req_rcvd++;
        r          = '0;
        r.pkt_type = e_return_int_wb;
        r.data     = p.payload;
        r.x_cord   = p.src_x_cord;
        r.y_cord   = p.src_y_cord;
        resp_q.push_back(r);
      end

      // send a response
      if (!rev_v_r || link_in.rev.ready_and_rev) begin
        if (resp_q.size() > 0 && ($urandom % 2 == 0)) begin
          rev_pkt_r <= resp_q.pop_front();
          rev_v_r   <= 1'b1;
        end
        else rev_v_r <= 1'b0;
      end

      // receive a response
      if (link_in.rev.v & rev_rdy_r) begin
        r = link_in.rev.data;
        s = int'(r.data[31:16]);
        d = int'(r.data[15:0]);
        if (r.x_cord != my_x_lp || r.y_cord != my_y_lp || s != my_id_p || d >= NUM_EP || !pending[d]) begin
          $error("ep %0d (%0d,%0d): bad response dest=(%0d,%0d) tag=%0d->%0d",
                 my_id_p, my_x_lp, my_y_lp, r.x_cord, r.y_cord, s, d);
          errs++;
        end
        else begin
          pending[d] = 1'b0;
          resp_rcvd++;
        end
      end

      fwd_rdy_r <= ($urandom % 4) != 0;
      rev_rdy_r <= ($urandom % 4) != 0;
    end
  end

endmodule
