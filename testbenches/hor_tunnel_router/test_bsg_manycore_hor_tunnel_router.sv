// Two pods (TL | TR), each ROWS x COLS stock dims-3 mesh_nodes with X ruche 2,
// joined by bsg_manycore_hor_tunnel_router on all four E/W edges.
//   edge 0: TL-west (outer, accelerators)   edge 1: TL-east (inner)
//   edge 2: TR-west (inner)                  edge 3: TR-east (outer, accelerators)
// Inner pair connected tunnel-to-tunnel directly (stands in for the SDR).
`include "bsg_manycore_defines.svh"

module test_bsg_manycore_hor_tunnel_router;
  import bsg_noc_pkg::*;
  import bsg_mesh_router_pkg::*;
  import bsg_manycore_pkg::*;
  import hor_tunnel_tb_pkg::*;

  localparam xw = 7, yw = 7, aw = 28, dw = 32, R = 2;
  localparam int NG = 2*COLS;
  localparam int fifo_els_lp [6:0] = '{2,2,2,2,2,2,2};

  `declare_bsg_manycore_link_sif_s(aw,dw,xw,yw);
  `declare_bsg_manycore_ruche_x_link_sif_s(aw,dw,xw,yw);

  logic clk, reset;
  initial begin clk = 0; forever #5 clk = ~clk; end

  // interior
  bsg_manycore_link_sif_s [ROWS-1:0][NG-1:0][RE:W] ilink_li, ilink_lo;
  bsg_manycore_link_sif_s [ROWS-1:0][NG-1:0]       iproc_li, iproc_lo;
  // edges
  bsg_manycore_link_sif_s         [ROWS-1:0][3:0]       epod_li, epod_lo, etun_li, etun_lo;
  bsg_manycore_link_sif_s         [ROWS-1:0][3:0][S:N]  ever_li, ever_lo;
  bsg_manycore_ruche_x_link_sif_s [ROWS-1:0][3:0]       eruche_li, eruche_lo;
  bsg_manycore_ruche_x_link_sif_s [ROWS-1:0][3:0][R-2:0] epass_li, epass_lo;
  // accelerators: [row][side]
  bsg_manycore_link_sif_s [ROWS-1:0][1:0] acc_li, acc_lo;

  logic [NUM_EP-1:0] done;
  int req_rcvd [NUM_EP];
  int ep_err   [NUM_EP];

  function automatic int edge_x(int e);
    int pod = e / 2;
    return (e % 2 == 0) ? (4 + COLS*pod - 1) : (4 + COLS*pod + COLS);
  endfunction

  for (genvar r = 0; r < ROWS; r++) begin: g_r
    localparam logic [yw-1:0] Y = yw'(1 + r);

    // ---------------- interior routers ----------------
    for (genvar g = 0; g < NG; g++) begin: g_g
      localparam int c  = g % COLS;
      localparam int we = 2*(g / COLS);      // this pod's west edge index
      localparam int ee = 2*(g / COLS) + 1;  // this pod's east edge index

      bsg_manycore_mesh_node #(
        .x_cord_width_p(xw), .y_cord_width_p(yw), .data_width_p(dw), .addr_width_p(aw)
        ,.dims_p(3), .ruche_factor_X_p(R)
        ,.fwd_fifo_els_p(fifo_els_lp), .rev_fifo_els_p(fifo_els_lp)
      ) rtr (
        .clk_i(clk), .reset_i(reset)
        ,.links_sif_i(ilink_li[r][g]), .links_sif_o(ilink_lo[r][g])
        ,.proc_link_sif_i(iproc_li[r][g]), .proc_link_sif_o(iproc_lo[r][g])
        ,.global_x_i(xw'(4 + g)), .global_y_i(Y)
      );

      hor_tunnel_tb_ep #(.my_id_p(r*NG + g)) ep (
        .clk_i(clk), .reset_i(reset)
        ,.link_sif_i(iproc_lo[r][g]), .link_sif_o(iproc_li[r][g])
        ,.done_o(done[r*NG + g]), .req_rcvd_o(req_rcvd[r*NG + g]), .err_o(ep_err[r*NG + g])
      );

      // local W
      if (c > 0) begin: lw
        assign ilink_li[r][g][W] = ilink_lo[r][g-1][E];
      end else begin: lw
        assign ilink_li[r][g][W] = epod_lo[r][we];
        assign epod_li[r][we]    = ilink_lo[r][g][W];
      end
      // local E
      if (c < COLS-1) begin: le
        assign ilink_li[r][g][E] = ilink_lo[r][g+1][W];
      end else begin: le
        assign ilink_li[r][g][E] = epod_lo[r][ee];
        assign epod_li[r][ee]    = ilink_lo[r][g][E];
      end
      // ruche W (output of g lands at c-2)
      if (c >= 2) begin: rw
        assign ilink_li[r][g][RW] = ilink_lo[r][g-2][RE];
      end else if (c == 1) begin: rw   // lands on the west edge router
        assign eruche_li[r][we].fwd = `bsg_manycore_link_sif_fwd_filter_src_y(xw,yw,ilink_lo[r][g][RW].fwd);
        assign eruche_li[r][we].rev = `bsg_manycore_link_sif_rev_filter_dest_y(xw,yw,ilink_lo[r][g][RW].rev);
        assign ilink_li[r][g][RW].fwd = `bsg_manycore_ruche_x_link_fwd_inject_src_y(xw,yw,eruche_lo[r][we].fwd,Y);
        assign ilink_li[r][g][RW].rev = `bsg_manycore_ruche_x_link_rev_inject_dest_y(xw,yw,eruche_lo[r][we].rev,Y);
      end else begin: rw               // passes over the west edge router
`ifdef BREAK_PASS
        assign epass_li[r][we][0] = '0;
`else
        assign epass_li[r][we][0].fwd = `bsg_manycore_link_sif_fwd_filter_src_y(xw,yw,ilink_lo[r][g][RW].fwd);
        assign epass_li[r][we][0].rev = `bsg_manycore_link_sif_rev_filter_dest_y(xw,yw,ilink_lo[r][g][RW].rev);
`endif
        assign ilink_li[r][g][RW].fwd = `bsg_manycore_ruche_x_link_fwd_inject_src_y(xw,yw,epass_lo[r][we][0].fwd,Y);
        assign ilink_li[r][g][RW].rev = `bsg_manycore_ruche_x_link_rev_inject_dest_y(xw,yw,epass_lo[r][we][0].rev,Y);
      end
      // ruche E (output of g lands at c+2)
      if (c <= COLS-3) begin: re
        assign ilink_li[r][g][RE] = ilink_lo[r][g+2][RW];
      end else if (c == COLS-2) begin: re   // lands on the east edge router
        assign eruche_li[r][ee].fwd = `bsg_manycore_link_sif_fwd_filter_src_y(xw,yw,ilink_lo[r][g][RE].fwd);
        assign eruche_li[r][ee].rev = `bsg_manycore_link_sif_rev_filter_dest_y(xw,yw,ilink_lo[r][g][RE].rev);
        assign ilink_li[r][g][RE].fwd = `bsg_manycore_ruche_x_link_fwd_inject_src_y(xw,yw,eruche_lo[r][ee].fwd,Y);
        assign ilink_li[r][g][RE].rev = `bsg_manycore_ruche_x_link_rev_inject_dest_y(xw,yw,eruche_lo[r][ee].rev,Y);
      end else begin: re                    // passes over the east edge router
`ifdef BREAK_PASS
        assign epass_li[r][ee][0] = '0;
`else
        assign epass_li[r][ee][0].fwd = `bsg_manycore_link_sif_fwd_filter_src_y(xw,yw,ilink_lo[r][g][RE].fwd);
        assign epass_li[r][ee][0].rev = `bsg_manycore_link_sif_rev_filter_dest_y(xw,yw,ilink_lo[r][g][RE].rev);
`endif
        assign ilink_li[r][g][RE].fwd = `bsg_manycore_ruche_x_link_fwd_inject_src_y(xw,yw,epass_lo[r][ee][0].fwd,Y);
        assign ilink_li[r][g][RE].rev = `bsg_manycore_ruche_x_link_rev_inject_dest_y(xw,yw,epass_lo[r][ee][0].rev,Y);
      end
      // N/S
      if (r > 0) begin: ln
        assign ilink_li[r][g][N] = ilink_lo[r-1][g][S];
      end else begin: ln
        assign ilink_li[r][g][N] = '0;
        always @(negedge clk) if (!reset && (ilink_lo[r][g][N].fwd.v || ilink_lo[r][g][N].rev.v))
          $error("interior (%0d,%0d) sent off the top", 4+g, 1+r);
      end
      if (r < ROWS-1) begin: ls
        assign ilink_li[r][g][S] = ilink_lo[r+1][g][N];
      end else begin: ls
        assign ilink_li[r][g][S] = '0;
        always @(negedge clk) if (!reset && (ilink_lo[r][g][S].fwd.v || ilink_lo[r][g][S].rev.v))
          $error("interior (%0d,%0d) sent off the bottom", 4+g, 1+r);
      end
    end

    // ---------------- edge tunnel routers ----------------
    for (genvar e = 0; e < 4; e++) begin: g_e
      localparam bit west  = (e % 2 == 0);
      localparam bit inner = (e == 1) || (e == 2);

      bsg_manycore_hor_tunnel_router #(
        .addr_width_p(aw), .data_width_p(dw), .x_cord_width_p(xw), .y_cord_width_p(yw)
        ,.ruche_factor_X_p(R), .west_edge_p(west)
      ) tr (
        .clk_i(clk), .reset_i(reset)
        ,.inner_edge_i(inner)
        ,.pod_link_sif_i(epod_li[r][e]), .pod_link_sif_o(epod_lo[r][e])
        ,.pod_ruche_link_i(eruche_li[r][e]), .pod_ruche_link_o(eruche_lo[r][e])
        ,.pass_ruche_link_i(epass_li[r][e]), .pass_ruche_link_o(epass_lo[r][e])
        ,.ver_link_sif_i(ever_li[r][e]), .ver_link_sif_o(ever_lo[r][e])
        ,.tunnel_link_sif_i(etun_li[r][e]), .tunnel_link_sif_o(etun_lo[r][e])
        ,.global_x_i(xw'(edge_x(e))), .global_y_i(Y)
      );

      // edge-column chain
      if (r > 0) begin: cn
        assign ever_li[r][e][N] = ever_lo[r-1][e][S];
      end else begin: cn
        assign ever_li[r][e][N] = '0;
        always @(negedge clk) if (!reset && (ever_lo[r][e][N].fwd.v || ever_lo[r][e][N].rev.v))
          $error("edge %0d row %0d sent off the top of the column", e, r);
      end
      if (r < ROWS-1) begin: cs
        assign ever_li[r][e][S] = ever_lo[r+1][e][N];
      end else begin: cs
        assign ever_li[r][e][S] = '0;
        always @(negedge clk) if (!reset && (ever_lo[r][e][S].fwd.v || ever_lo[r][e][S].rev.v))
          $error("edge %0d row %0d sent off the bottom of the column", e, r);
      end

      // per merge-input transfer counts, and chain transfers
      int mfwd [6], mrev [6], chain;
      initial begin for (int k = 0; k < 6; k++) begin mfwd[k] = 0; mrev[k] = 0; end chain = 0; end
      always @(posedge clk) if (!reset) begin
        for (int k = 0; k < 6; k++) begin
          if (tr.fwd_merge_v_li[k] & tr.fwd_merge_yumi_lo[k]) mfwd[k]++;
          if (tr.rev_merge_v_li[k] & tr.rev_merge_yumi_lo[k]) mrev[k]++;
        end
        if (r < ROWS-1) begin
          if (ever_lo[r][e][S].fwd.v & ever_li[r][e][S].fwd.ready_and_rev) chain++;
          if (ever_lo[r][e][S].rev.v & ever_li[r][e][S].rev.ready_and_rev) chain++;
        end
        if (r > 0) begin
          if (ever_lo[r][e][N].fwd.v & ever_li[r][e][N].fwd.ready_and_rev) chain++;
          if (ever_lo[r][e][N].rev.v & ever_li[r][e][N].rev.ready_and_rev) chain++;
        end
      end
      final $display("edge %0d %s row %0d: fwd merge P=%0d out=%0d outR=%0d N=%0d S=%0d pass=%0d | rev P=%0d out=%0d outR=%0d N=%0d S=%0d pass=%0d | chain=%0d",
                     e, inner ? "inner" : "outer", r, mfwd[0], mfwd[1], mfwd[2], mfwd[3], mfwd[4], mfwd[5],
                     mrev[0], mrev[1], mrev[2], mrev[3], mrev[4], mrev[5], chain);
    end

    // tunnels: inner pair back to back, outer to accelerators
    assign etun_li[r][1] = etun_lo[r][2];
    assign etun_li[r][2] = etun_lo[r][1];
    assign etun_li[r][0] = acc_lo[r][0];
    assign acc_li[r][0]  = etun_lo[r][0];
    assign etun_li[r][3] = acc_lo[r][1];
    assign acc_li[r][1]  = etun_lo[r][3];

    for (genvar sd = 0; sd < 2; sd++) begin: g_acc
      hor_tunnel_tb_ep #(.my_id_p(NUM_INT + sd*ROWS + r)) ep (
        .clk_i(clk), .reset_i(reset)
        ,.link_sif_i(acc_li[r][sd]), .link_sif_o(acc_lo[r][sd])
        ,.done_o(done[NUM_INT + sd*ROWS + r]), .req_rcvd_o(req_rcvd[NUM_INT + sd*ROWS + r])
        ,.err_o(ep_err[NUM_INT + sd*ROWS + r])
      );
    end
  end

  initial begin
    int cyc, bad, errs;
    reset = 1;
    repeat (10) @(posedge clk);
    reset = 0;
    for (cyc = 0; cyc < 200000 && !(&done); cyc++) @(posedge clk);
    repeat (50) @(posedge clk);
    bad = 0; errs = 0;
    for (int i = 0; i < NUM_EP; i++) begin
      errs += ep_err[i];
      if (req_rcvd[i] != NUM_EP-1) begin
        bad++;
        $display("ep %0d (%0d,%0d) received %0d requests, expected %0d", i, ep_x(i), ep_y(i), req_rcvd[i], NUM_EP-1);
      end
      if (!done[i]) begin
        bad++;
        $display("ep %0d (%0d,%0d) did not get all its responses", i, ep_x(i), ep_y(i));
      end
    end
    if (bad == 0 && errs == 0 && (&done))
      $display("PASS: %0d endpoints, %0d requests + %0d responses delivered in %0d cycles",
               NUM_EP, NUM_EP*(NUM_EP-1), NUM_EP*(NUM_EP-1), cyc);
    else
      $fatal(1, "FAIL: %0d endpoint problems, %0d packet errors, cycles=%0d", bad, errs, cyc);
    $finish;
  end

endmodule
