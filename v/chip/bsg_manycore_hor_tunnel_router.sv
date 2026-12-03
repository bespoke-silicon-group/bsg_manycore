/**
 *    bsg_manycore_hor_tunnel_router.sv
 *
 *    E/W edge router for an SDR-delimited pod.
 *
 *    Same position as bsg_manycore_hor_io_router: x = (first pod column - 1) on
 *    the west edge, (last pod column + 1) on the east edge, one per row.
 *
 *    Everything the router sends out of the pod (P, outward local, outward
 *    ruche), plus the ruche lanes that pass over this router, is merged onto
 *    the tunnel link (one link per network, carried over SDR). Everything that
 *    arrives on the tunnel enters the router's P input and is routed from
 *    scratch by the stock decoder.
 *
 *    inner_edge_i is a static strap, tied at the top level:
 *      0: outer edge. The tunnel goes to an accelerator. N/S chain the edge
 *         column, so requests reach accelerators in other rows (X-first) and
 *         accelerator responses travel Y first.
 *      1: inner edge. The tunnel goes to the neighbour pod's edge router. N/S
 *         outputs are merged into the tunnel too and the chain is ignored, so
 *         packets for the neighbour's boundary column cross first and turn Y
 *         in the neighbour's real column.
 *
 *    Merge input order: 0 P, 1 outward local, 2 outward ruche, 3 N, 4 S,
 *                       5.. pass-over ruche lanes.
 */

`include "bsg_manycore_defines.svh"

module bsg_manycore_hor_tunnel_router
  import bsg_noc_pkg::*;
  import bsg_manycore_pkg::*;
  import bsg_mesh_router_pkg::*;
  #(`BSG_INV_PARAM(addr_width_p)
    , `BSG_INV_PARAM(data_width_p)
    , `BSG_INV_PARAM(x_cord_width_p)
    , `BSG_INV_PARAM(y_cord_width_p)
    , `BSG_INV_PARAM(ruche_factor_X_p)

    // 1: west edge of the pod (outward side is W); 0: east edge (outward side is E)
    , `BSG_INV_PARAM(west_edge_p)

    , localparam dims_lp = 3
    , localparam num_pass_lp = ruche_factor_X_p-1
    , localparam num_merge_lp = 5 + num_pass_lp

    , parameter int fwd_fifo_els_p[dims_lp*2:0] = '{2,2,2,2,2,2,2}
    , parameter int rev_fifo_els_p[dims_lp*2:0] = '{2,2,2,2,2,2,2}
    // input FIFO on each pass-over lane, so the lane's ready does not depend on
    // the merge (same decoupling a router input port gives)
    , parameter pass_fifo_els_p = 2

    , localparam link_sif_width_lp =
      `bsg_manycore_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
    , localparam ruche_x_link_sif_width_lp =
      `bsg_manycore_ruche_x_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
    , localparam fwd_width_lp =
      `bsg_manycore_packet_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
    , localparam rev_width_lp =
      `bsg_manycore_return_packet_width(x_cord_width_p,y_cord_width_p,data_width_p)
  )
  (
    input clk_i
    , input reset_i

    // static strap: 1 = inner edge (neighbour pod), 0 = outer edge (accelerator)
    , input inner_edge_i

    // pod side: local link, and the ruche lane that lands on this router
    , input  [link_sif_width_lp-1:0] pod_link_sif_i
    , output [link_sif_width_lp-1:0] pod_link_sif_o
    , input  [ruche_x_link_sif_width_lp-1:0] pod_ruche_link_i
    , output [ruche_x_link_sif_width_lp-1:0] pod_ruche_link_o

    // pod side: the R-1 ruche lanes that pass over this router (true polarity)
    , input  [num_pass_lp-1:0][ruche_x_link_sif_width_lp-1:0] pass_ruche_link_i
    , output [num_pass_lp-1:0][ruche_x_link_sif_width_lp-1:0] pass_ruche_link_o

    // edge column chain (used on outer edges only)
    , input  [S:N][link_sif_width_lp-1:0] ver_link_sif_i
    , output [S:N][link_sif_width_lp-1:0] ver_link_sif_o

    // tunnel: to the P-port SDR
    , input  [link_sif_width_lp-1:0] tunnel_link_sif_i
    , output [link_sif_width_lp-1:0] tunnel_link_sif_o

    , input [x_cord_width_p-1:0] global_x_i
    , input [y_cord_width_p-1:0] global_y_i
  );

  // which router ports face into the pod and which face out
  localparam bit west_lp  = (west_edge_p != 0);
  localparam in_dir_lp    = west_lp ? E  : W;
  localparam out_dir_lp   = west_lp ? W  : E;
  localparam in_ruche_lp  = west_lp ? RE : RW;
  localparam out_ruche_lp = west_lp ? RW : RE;

  // Nothing arrives from outside except through P, so stub the outward inputs.
  // Stubbing only removes the input FIFO; the outward outputs stay live and
  // are merged into the tunnel.
  //                    RE, RW, S, N, E, W
  localparam [5:0] stub_lp = west_lp ? 6'b010001 : 6'b100010;

  `declare_bsg_manycore_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  `declare_bsg_manycore_ruche_x_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);

  bsg_manycore_link_sif_s [RE:W] link_sif_li, link_sif_lo;
  bsg_manycore_link_sif_s proc_link_sif_li, proc_link_sif_lo;

  bsg_manycore_link_sif_s pod_link_sif_in, tunnel_link_sif_in, tunnel_link_sif_out;
  bsg_manycore_link_sif_s [S:N] ver_link_sif_in, ver_link_sif_out;
  bsg_manycore_ruche_x_link_sif_s pod_ruche_link_in, pod_ruche_link_out;
  bsg_manycore_ruche_x_link_sif_s [num_pass_lp-1:0] pass_ruche_link_in, pass_ruche_link_out;

  assign pod_link_sif_in    = pod_link_sif_i;
  assign pod_ruche_link_in  = pod_ruche_link_i;
  assign pass_ruche_link_in = pass_ruche_link_i;
  assign ver_link_sif_in    = ver_link_sif_i;
  assign tunnel_link_sif_in = tunnel_link_sif_i;

  assign pod_ruche_link_o  = pod_ruche_link_out;
  assign pass_ruche_link_o = pass_ruche_link_out;
  assign ver_link_sif_o    = ver_link_sif_out;
  assign tunnel_link_sif_o = tunnel_link_sif_out;

  bsg_manycore_mesh_node #(
    .x_cord_width_p(x_cord_width_p)
    ,.y_cord_width_p(y_cord_width_p)
    ,.data_width_p(data_width_p)
    ,.addr_width_p(addr_width_p)
    ,.dims_p(dims_lp)
    ,.ruche_factor_X_p(ruche_factor_X_p)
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


  // pod side: local link and the lane that lands here (as in hor_io_router)
  assign link_sif_li[in_dir_lp] = pod_link_sif_in;
  assign pod_link_sif_o = link_sif_lo[in_dir_lp];

  assign link_sif_li[in_ruche_lp].fwd =
    `bsg_manycore_ruche_x_link_fwd_inject_src_y(x_cord_width_p,y_cord_width_p,pod_ruche_link_in.fwd,global_y_i);
  assign link_sif_li[in_ruche_lp].rev =
    `bsg_manycore_ruche_x_link_rev_inject_dest_y(x_cord_width_p,y_cord_width_p,pod_ruche_link_in.rev,global_y_i);
  assign pod_ruche_link_out.fwd =
    `bsg_manycore_link_sif_fwd_filter_src_y(x_cord_width_p,y_cord_width_p,link_sif_lo[in_ruche_lp].fwd);
  assign pod_ruche_link_out.rev =
    `bsg_manycore_link_sif_rev_filter_dest_y(x_cord_width_p,y_cord_width_p,link_sif_lo[in_ruche_lp].rev);


  // outward local and ruche: inputs stubbed, outputs -> merge[1], merge[2]
  assign link_sif_li[out_dir_lp].fwd   = '{ready_and_rev: fwd_merge_yumi_lo[1], default: '0};
  assign link_sif_li[out_dir_lp].rev   = '{ready_and_rev: rev_merge_yumi_lo[1], default: '0};
  assign link_sif_li[out_ruche_lp].fwd = '{ready_and_rev: fwd_merge_yumi_lo[2], default: '0};
  assign link_sif_li[out_ruche_lp].rev = '{ready_and_rev: rev_merge_yumi_lo[2], default: '0};

  assign fwd_merge_v_li[1]    = link_sif_lo[out_dir_lp].fwd.v;
  assign fwd_merge_data_li[1] = link_sif_lo[out_dir_lp].fwd.data;
  assign rev_merge_v_li[1]    = link_sif_lo[out_dir_lp].rev.v;
  assign rev_merge_data_li[1] = link_sif_lo[out_dir_lp].rev.data;
  assign fwd_merge_v_li[2]    = link_sif_lo[out_ruche_lp].fwd.v;
  assign fwd_merge_data_li[2] = link_sif_lo[out_ruche_lp].fwd.data;
  assign rev_merge_v_li[2]    = link_sif_lo[out_ruche_lp].rev.v;
  assign rev_merge_data_li[2] = link_sif_lo[out_ruche_lp].rev.data;


  // N/S: the strap
  //   outer: router <-> column chain
  //   inner: router outputs -> merge[3], merge[4]; chain inputs ignored
  for (genvar d = int'(N); d <= int'(S); d++) begin: ns
    localparam m = (d == int'(N)) ? 3 : 4;

    assign link_sif_li[d].fwd = '{v: ver_link_sif_in[d].fwd.v & ~inner_edge_i
                                 , data: ver_link_sif_in[d].fwd.data
                                 , ready_and_rev: inner_edge_i ? fwd_merge_yumi_lo[m]
                                                               : ver_link_sif_in[d].fwd.ready_and_rev};
    assign link_sif_li[d].rev = '{v: ver_link_sif_in[d].rev.v & ~inner_edge_i
                                 , data: ver_link_sif_in[d].rev.data
                                 , ready_and_rev: inner_edge_i ? rev_merge_yumi_lo[m]
                                                               : ver_link_sif_in[d].rev.ready_and_rev};

    assign ver_link_sif_out[d].fwd = '{v: link_sif_lo[d].fwd.v & ~inner_edge_i
                                      , data: link_sif_lo[d].fwd.data
                                      , ready_and_rev: link_sif_lo[d].fwd.ready_and_rev};
    assign ver_link_sif_out[d].rev = '{v: link_sif_lo[d].rev.v & ~inner_edge_i
                                      , data: link_sif_lo[d].rev.data
                                      , ready_and_rev: link_sif_lo[d].rev.ready_and_rev};

    assign fwd_merge_v_li[m]    = link_sif_lo[d].fwd.v & inner_edge_i;
    assign fwd_merge_data_li[m] = link_sif_lo[d].fwd.data;
    assign rev_merge_v_li[m]    = link_sif_lo[d].rev.v & inner_edge_i;
    assign rev_merge_data_li[m] = link_sif_lo[d].rev.data;
  end


  // pass-over lanes: pod -> FIFO -> merge[5..]. Nothing goes back into the
  // pod on these lanes (that direction carries no traffic).
  for (genvar i = 0; i < num_pass_lp; i++) begin: pass
    bsg_manycore_link_sif_s lane_in;
    logic fwd_ready_lo, rev_ready_lo;

    assign lane_in.fwd =
      `bsg_manycore_ruche_x_link_fwd_inject_src_y(x_cord_width_p,y_cord_width_p,pass_ruche_link_in[i].fwd,global_y_i);
    assign lane_in.rev =
      `bsg_manycore_ruche_x_link_rev_inject_dest_y(x_cord_width_p,y_cord_width_p,pass_ruche_link_in[i].rev,global_y_i);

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
  end
`endif

endmodule

`BSG_ABSTRACT_MODULE(bsg_manycore_hor_tunnel_router)
