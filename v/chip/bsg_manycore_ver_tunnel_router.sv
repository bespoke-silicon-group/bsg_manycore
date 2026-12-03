/**
 *    bsg_manycore_ver_tunnel_router.sv
 *
 *    N/S edge router for an SDR-delimited pod, the Y counterpart of
 *    bsg_manycore_hor_tunnel_router. One per pod column, at
 *    y = (first pod row - 1) on the north edge, (last pod row + 1) on the south
 *    edge.
 *
 *    Everything the router sends anywhere but into the pod (P, outward local,
 *    outward ruche, W, E), plus the Y ruche lanes that pass over this router, is
 *    merged onto the tunnel link (one link per network, carried over SDR).
 *    Everything that arrives on the tunnel enters the router's P input and is
 *    routed from scratch by the stock decoder. Y ruche therefore stops at pod
 *    boundaries.
 *
 *    There is no strap and no E/W chain. A request reaches this router only
 *    after X routing is done, so it never turns here. A response turns here
 *    only when its destination row is this router's row, which on a
 *    back-to-back pair is the neighbour block's boundary row. W/E therefore go
 *    into the tunnel and the response turns in the neighbour's real row. An E/W
 *    chain would not work anyway: the stock dims-4 decoder asks for X ruche
 *    once a response is moving along a row, and the edge row has none. A block
 *    attached to a N/S tunnel must therefore route between its own columns,
 *    like a pod does.
 *
 *    Merge input order: 0 P, 1 outward local, 2 outward ruche, 3 W, 4 E,
 *                       5.. pass-over ruche lanes.
 */

`include "bsg_manycore_defines.svh"

module bsg_manycore_ver_tunnel_router
  import bsg_noc_pkg::*;
  import bsg_manycore_pkg::*;
  import bsg_mesh_router_pkg::*;
  #(`BSG_INV_PARAM(addr_width_p)
    , `BSG_INV_PARAM(data_width_p)
    , `BSG_INV_PARAM(x_cord_width_p)
    , `BSG_INV_PARAM(y_cord_width_p)
    // same values as the pod, so the decoder matches the pod's routers
    , `BSG_INV_PARAM(ruche_factor_X_p)
    , `BSG_INV_PARAM(ruche_factor_Y_p)

    // 1: north edge of the pod (outward side is N); 0: south edge (outward side is S)
    , `BSG_INV_PARAM(north_edge_p)

    , localparam dims_lp = 4
    , localparam num_pass_lp = ruche_factor_Y_p-1
    , localparam num_merge_lp = 5 + num_pass_lp

    , parameter int fwd_fifo_els_p[dims_lp*2:0] = '{2,2,2,2,2,2,2,2,2}
    , parameter int rev_fifo_els_p[dims_lp*2:0] = '{2,2,2,2,2,2,2,2,2}
    // input FIFO on each pass-over lane (see bsg_manycore_hor_tunnel_router)
    , parameter pass_fifo_els_p = 2

    , localparam link_sif_width_lp =
      `bsg_manycore_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
    , localparam ruche_y_link_sif_width_lp =
      `bsg_manycore_ruche_y_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
    , localparam fwd_width_lp =
      `bsg_manycore_packet_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
    , localparam rev_width_lp =
      `bsg_manycore_return_packet_width(x_cord_width_p,y_cord_width_p,data_width_p)
  )
  (
    input clk_i
    , input reset_i

    // pod side: local link, and the ruche lane that lands on this router
    , input  [link_sif_width_lp-1:0] pod_link_sif_i
    , output [link_sif_width_lp-1:0] pod_link_sif_o
    , input  [ruche_y_link_sif_width_lp-1:0] pod_ruche_link_i
    , output [ruche_y_link_sif_width_lp-1:0] pod_ruche_link_o

    // pod side: the R-1 ruche lanes that pass over this router
    , input  [num_pass_lp-1:0][ruche_y_link_sif_width_lp-1:0] pass_ruche_link_i
    , output [num_pass_lp-1:0][ruche_y_link_sif_width_lp-1:0] pass_ruche_link_o

    // tunnel: to the SDR
    , input  [link_sif_width_lp-1:0] tunnel_link_sif_i
    , output [link_sif_width_lp-1:0] tunnel_link_sif_o

    , input [x_cord_width_p-1:0] global_x_i
    , input [y_cord_width_p-1:0] global_y_i
  );

  // which router ports face into the pod and which face out
  localparam bit north_lp = (north_edge_p != 0);
  localparam in_dir_lp    = north_lp ? S  : N;
  localparam out_dir_lp   = north_lp ? N  : S;
  localparam in_ruche_lp  = north_lp ? RS : RN;
  localparam out_ruche_lp = north_lp ? RN : RS;

  // Nothing arrives except from the pod side and P. Stub every other input;
  // the outputs stay live (RE/RW are never requested, see the assertion).
  //                    RS, RN, RE, RW, S, N, E, W
  localparam [7:0] stub_lp = north_lp ? 8'b0111_0111 : 8'b1011_1011;

  `declare_bsg_manycore_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  `declare_bsg_manycore_ruche_y_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);

  bsg_manycore_link_sif_s [RS:W] link_sif_li, link_sif_lo;
  bsg_manycore_link_sif_s proc_link_sif_li, proc_link_sif_lo;

  bsg_manycore_link_sif_s pod_link_sif_in, tunnel_link_sif_in, tunnel_link_sif_out;
  bsg_manycore_ruche_y_link_sif_s pod_ruche_link_in, pod_ruche_link_out;
  bsg_manycore_ruche_y_link_sif_s [num_pass_lp-1:0] pass_ruche_link_in, pass_ruche_link_out;

  assign pod_link_sif_in    = pod_link_sif_i;
  assign pod_ruche_link_in  = pod_ruche_link_i;
  assign pass_ruche_link_in = pass_ruche_link_i;
  assign tunnel_link_sif_in = tunnel_link_sif_i;

  assign pod_ruche_link_o  = pod_ruche_link_out;
  assign pass_ruche_link_o = pass_ruche_link_out;
  assign tunnel_link_sif_o = tunnel_link_sif_out;

  bsg_manycore_mesh_node #(
    .x_cord_width_p(x_cord_width_p)
    ,.y_cord_width_p(y_cord_width_p)
    ,.data_width_p(data_width_p)
    ,.addr_width_p(addr_width_p)
    ,.dims_p(dims_lp)
    ,.ruche_factor_X_p(ruche_factor_X_p)
    ,.ruche_factor_Y_p(ruche_factor_Y_p)
    ,.stub_p(stub_lp)
    ,.fwd_fifo_els_p(fwd_fifo_els_p)
    ,.rev_fifo_els_p(rev_fifo_els_p)
  ) rtr (
    .clk_i(clk_i)
    ,.reset_i(reset_i)
    ,.links_sif_i(link_sif_li)
    ,.links_sif_o(link_sif_lo)
    ,.proc_link_sif_i(proc_link_sif_li)
    ,.proc_link_sif_o(proc_link_sif_lo)
    ,.global_x_i(global_x_i)
    ,.global_y_i(global_y_i)
  );


  // merge (one per network) onto the tunnel
  logic [num_merge_lp-1:0]                   fwd_merge_v_li, fwd_merge_yumi_lo;
  logic [num_merge_lp-1:0][fwd_width_lp-1:0] fwd_merge_data_li;
  logic [num_merge_lp-1:0]                   rev_merge_v_li, rev_merge_yumi_lo;
  logic [num_merge_lp-1:0][rev_width_lp-1:0] rev_merge_data_li;
  logic fwd_merge_v_lo, rev_merge_v_lo;

  bsg_round_robin_n_to_1 #(
    .width_p(fwd_width_lp)
    ,.num_in_p(num_merge_lp)
    ,.strict_p(0)
  ) fwd_merge (
    .clk_i(clk_i)
    ,.reset_i(reset_i)
    ,.data_i(fwd_merge_data_li)
    ,.v_i(fwd_merge_v_li)
    ,.yumi_o(fwd_merge_yumi_lo)
    ,.v_o(fwd_merge_v_lo)
    ,.data_o(tunnel_link_sif_out.fwd.data)
    ,.tag_o()
    ,.yumi_i(fwd_merge_v_lo & tunnel_link_sif_in.fwd.ready_and_rev)
  );

  bsg_round_robin_n_to_1 #(
    .width_p(rev_width_lp)
    ,.num_in_p(num_merge_lp)
    ,.strict_p(0)
  ) rev_merge (
    .clk_i(clk_i)
    ,.reset_i(reset_i)
    ,.data_i(rev_merge_data_li)
    ,.v_i(rev_merge_v_li)
    ,.yumi_o(rev_merge_yumi_lo)
    ,.v_o(rev_merge_v_lo)
    ,.data_o(tunnel_link_sif_out.rev.data)
    ,.tag_o()
    ,.yumi_i(rev_merge_v_lo & tunnel_link_sif_in.rev.ready_and_rev)
  );

  assign tunnel_link_sif_out.fwd.v = fwd_merge_v_lo;
  assign tunnel_link_sif_out.rev.v = rev_merge_v_lo;


  // tunnel -> P input; P output -> merge[0]
  assign proc_link_sif_li.fwd = '{v: tunnel_link_sif_in.fwd.v, data: tunnel_link_sif_in.fwd.data
                                 , ready_and_rev: fwd_merge_yumi_lo[0]};
  assign proc_link_sif_li.rev = '{v: tunnel_link_sif_in.rev.v, data: tunnel_link_sif_in.rev.data
                                 , ready_and_rev: rev_merge_yumi_lo[0]};
  assign tunnel_link_sif_out.fwd.ready_and_rev = proc_link_sif_lo.fwd.ready_and_rev;
  assign tunnel_link_sif_out.rev.ready_and_rev = proc_link_sif_lo.rev.ready_and_rev;

  assign fwd_merge_v_li[0]    = proc_link_sif_lo.fwd.v;
  assign fwd_merge_data_li[0] = proc_link_sif_lo.fwd.data;
  assign rev_merge_v_li[0]    = proc_link_sif_lo.rev.v;
  assign rev_merge_data_li[0] = proc_link_sif_lo.rev.data;


  // pod side: local link and the lane that lands here. Requests on Y ruche
  // have finished X routing, so their dest x is this column's x.
  assign link_sif_li[in_dir_lp] = pod_link_sif_in;
  assign pod_link_sif_o = link_sif_lo[in_dir_lp];

  assign link_sif_li[in_ruche_lp].fwd =
    `bsg_manycore_ruche_y_link_fwd_inject_dest_x(x_cord_width_p,pod_ruche_link_in.fwd,global_x_i);
  assign link_sif_li[in_ruche_lp].rev = pod_ruche_link_in.rev;
  assign pod_ruche_link_out.fwd =
    `bsg_manycore_link_sif_fwd_filter_dest_x(x_cord_width_p,link_sif_lo[in_ruche_lp].fwd);
  assign pod_ruche_link_out.rev = link_sif_lo[in_ruche_lp].rev;


  // outward local, outward ruche, W, E: inputs stubbed, outputs -> merge[1..4]
  localparam int merge_dir_lp [4] = '{int'(out_dir_lp), int'(out_ruche_lp), int'(W), int'(E)};
  for (genvar m = 1; m <= 4; m++) begin: mrg
    localparam d = merge_dir_lp[m-1];
    assign link_sif_li[d].fwd = '{ready_and_rev: fwd_merge_yumi_lo[m], default: '0};
    assign link_sif_li[d].rev = '{ready_and_rev: rev_merge_yumi_lo[m], default: '0};
    assign fwd_merge_v_li[m]    = link_sif_lo[d].fwd.v;
    assign fwd_merge_data_li[m] = link_sif_lo[d].fwd.data;
    assign rev_merge_v_li[m]    = link_sif_lo[d].rev.v;
    assign rev_merge_data_li[m] = link_sif_lo[d].rev.data;
  end

  // RE/RW: never requested
  assign link_sif_li[RE] = '0;
  assign link_sif_li[RW] = '0;


  // pass-over lanes: pod -> FIFO -> merge[5..]. Nothing goes back into the
  // pod on these lanes (that direction carries no traffic).
  for (genvar i = 0; i < num_pass_lp; i++) begin: pass
    bsg_manycore_link_sif_s lane_in;
    logic fwd_ready_lo, rev_ready_lo;

    assign lane_in.fwd =
      `bsg_manycore_ruche_y_link_fwd_inject_dest_x(x_cord_width_p,pass_ruche_link_in[i].fwd,global_x_i);
    assign lane_in.rev = pass_ruche_link_in[i].rev;

    bsg_fifo_1r1w_small #(
      .width_p(fwd_width_lp)
      ,.els_p(pass_fifo_els_p)
    ) fwd_fifo (
      .clk_i(clk_i)
      ,.reset_i(reset_i)
      ,.v_i(lane_in.fwd.v)
      ,.ready_param_o(fwd_ready_lo)
      ,.data_i(lane_in.fwd.data)
      ,.v_o(fwd_merge_v_li[5+i])
      ,.data_o(fwd_merge_data_li[5+i])
      ,.yumi_i(fwd_merge_yumi_lo[5+i])
    );

    bsg_fifo_1r1w_small #(
      .width_p(rev_width_lp)
      ,.els_p(pass_fifo_els_p)
    ) rev_fifo (
      .clk_i(clk_i)
      ,.reset_i(reset_i)
      ,.v_i(lane_in.rev.v)
      ,.ready_param_o(rev_ready_lo)
      ,.data_i(lane_in.rev.data)
      ,.v_o(rev_merge_v_li[5+i])
      ,.data_o(rev_merge_data_li[5+i])
      ,.yumi_i(rev_merge_yumi_lo[5+i])
    );

    assign pass_ruche_link_out[i].fwd = '{ready_and_rev: fwd_ready_lo, default: '0};
    assign pass_ruche_link_out[i].rev = '{ready_and_rev: rev_ready_lo, default: '0};
  end


`ifndef BSG_HIDE_FROM_SYNTHESIS
  initial begin
    assert(ruche_factor_X_p >= 2) else $fatal(1, "tunnel router needs X ruche >= 2");
    assert(ruche_factor_Y_p >= 2) else $fatal(1, "tunnel router needs Y ruche >= 2");
  end

  always_ff @(negedge clk_i)
    if (~reset_i)
      assert (~(link_sif_lo[RE].fwd.v | link_sif_lo[RW].fwd.v | link_sif_lo[RE].rev.v | link_sif_lo[RW].rev.v))
        else $error("[BSG_ERROR] %m: packet routed to RE/RW at (%0d,%0d)", global_x_i, global_y_i);
`endif

endmodule

`BSG_ABSTRACT_MODULE(bsg_manycore_ver_tunnel_router)
