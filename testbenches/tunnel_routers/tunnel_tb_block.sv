// One hardened block of the testbench: ROWS x COLS stock dims-4 mesh_nodes
// (X and Y ruche 2) with an endpoint on each, a bsg_manycore_hor_tunnel_router
// at both ends of every row and a bsg_manycore_ver_tunnel_router at both ends of
// every column. HAS_S = 0 leaves out the south tunnel routers (DMA block).
// Everything leaving the block goes through a tunnel or the edge-column chain
// ends, like a pod hardened with SDR on every side.
`include "bsg_manycore_defines.svh"

module tunnel_tb_block
  import bsg_noc_pkg::*;
  import bsg_mesh_router_pkg::*;
  import bsg_manycore_pkg::*;
  import tunnel_tb_pkg::*;
  #(parameter int ROWS = 4
    , parameter int COLS = 4
    , parameter int X0 = 8
    , parameter int Y0 = 10
    , parameter int ID0 = 0
    , parameter bit HAS_S = 1
    , parameter string NAME = "blk"
    , localparam lw = `bsg_manycore_link_sif_width(AW,DW,XW,YW)
  )
  (input clk_i
   , input reset_i
   , input report_i

   // hor tunnel router straps
   , input inner_w_i
   , input inner_e_i

   // tunnels
   , input  [ROWS-1:0][lw-1:0] w_tun_i
   , output [ROWS-1:0][lw-1:0] w_tun_o
   , input  [ROWS-1:0][lw-1:0] e_tun_i
   , output [ROWS-1:0][lw-1:0] e_tun_o
   , input  [COLS-1:0][lw-1:0] n_tun_i
   , output [COLS-1:0][lw-1:0] n_tun_o
   , input  [COLS-1:0][lw-1:0] s_tun_i
   , output [COLS-1:0][lw-1:0] s_tun_o

   // ends of the edge-column chains: [0] west column, [1] east column
   , input  [1:0][lw-1:0] chain_n_i
   , output [1:0][lw-1:0] chain_n_o
   , input  [1:0][lw-1:0] chain_s_i
   , output [1:0][lw-1:0] chain_s_o

   , output logic done_o
   , output int bad_o
  );

  localparam int R = 2;
  localparam int fifo4_lp [8:0] = '{2,2,2,2,2,2,2,2,2};

  `declare_bsg_manycore_link_sif_s(AW,DW,XW,YW);
  `declare_bsg_manycore_ruche_x_link_sif_s(AW,DW,XW,YW);
  `declare_bsg_manycore_ruche_y_link_sif_s(AW,DW,XW,YW);

  // interior
  bsg_manycore_link_sif_s [ROWS-1:0][COLS-1:0][RS:W] il_li, il_lo;
  bsg_manycore_link_sif_s [ROWS-1:0][COLS-1:0]       ip_li, ip_lo;

  // hor tunnel routers: [row][0 west / 1 east]
  bsg_manycore_link_sif_s         [ROWS-1:0][1:0]      hpod_li, hpod_lo, htun_li, htun_lo;
  bsg_manycore_link_sif_s         [ROWS-1:0][1:0][S:N] hver_li, hver_lo;
  bsg_manycore_ruche_x_link_sif_s [ROWS-1:0][1:0]      hr_li, hr_lo;
  bsg_manycore_ruche_x_link_sif_s [ROWS-1:0][1:0][0:0] hpass_li, hpass_lo;

  // ver tunnel routers: [col][0 north / 1 south]
  bsg_manycore_link_sif_s         [COLS-1:0][1:0]      vpod_li, vpod_lo, vtun_li, vtun_lo;
  bsg_manycore_ruche_y_link_sif_s [COLS-1:0][1:0]      vr_li, vr_lo;
  bsg_manycore_ruche_y_link_sif_s [COLS-1:0][1:0][0:0] vpass_li, vpass_lo;

  logic [ROWS*COLS-1:0] done;
  int req_rcvd [ROWS*COLS];
  int ep_err   [ROWS*COLS];

  // transfer counters: [router][side][0 fwd / 1 rev][merge input]
  int hcnt [ROWS][2][2][6];
  int vcnt [COLS][2][2][6];
  int hchain [ROWS][2];


  // ------------------------------------------------------------------
  // interior routers and endpoints
  for (genvar r = 0; r < ROWS; r++) begin: g_r
    localparam logic [YW-1:0] Y = YW'(Y0 + r);

    for (genvar c = 0; c < COLS; c++) begin: g_c
      localparam logic [XW-1:0] X = XW'(X0 + c);
      localparam int id = r*COLS + c;

      bsg_manycore_mesh_node #(
        .x_cord_width_p(XW), .y_cord_width_p(YW), .data_width_p(DW), .addr_width_p(AW)
        ,.dims_p(4), .ruche_factor_X_p(R), .ruche_factor_Y_p(R)
        ,.fwd_fifo_els_p(fifo4_lp), .rev_fifo_els_p(fifo4_lp)
      ) rtr (
        .clk_i(clk_i), .reset_i(reset_i)
        ,.links_sif_i(il_li[r][c]), .links_sif_o(il_lo[r][c])
        ,.proc_link_sif_i(ip_li[r][c]), .proc_link_sif_o(ip_lo[r][c])
        ,.global_x_i(X), .global_y_i(Y)
      );

      tunnel_tb_ep #(.my_id_p(ID0 + id)) ep (
        .clk_i(clk_i), .reset_i(reset_i)
        ,.link_sif_i(ip_lo[r][c]), .link_sif_o(ip_li[r][c])
        ,.done_o(done[id]), .req_rcvd_o(req_rcvd[id]), .err_o(ep_err[id])
      );

      initial assert (ep_x(ID0 + id) == X0 + c && ep_y(ID0 + id) == Y0 + r)
        else $fatal(1, "%s: endpoint %0d coordinates do not match its router", NAME, ID0 + id);

      // ---- X ----
      if (c > 0) begin: lw_
        assign il_li[r][c][W] = il_lo[r][c-1][E];
      end else begin: lw_
        assign il_li[r][c][W] = hpod_lo[r][0];
        assign hpod_li[r][0]  = il_lo[r][c][W];
      end
      if (c < COLS-1) begin: le_
        assign il_li[r][c][E] = il_lo[r][c+1][W];
      end else begin: le_
        assign il_li[r][c][E] = hpod_lo[r][1];
        assign hpod_li[r][1]  = il_lo[r][c][E];
      end

      // ruche W: the output of column c lands on column c-2
      if (c >= 2) begin: rw_
        assign il_li[r][c][RW] = il_lo[r][c-2][RE];
      end else if (c == 1) begin: rw_   // lands on the west tunnel router
        assign hr_li[r][0].fwd = `bsg_manycore_link_sif_fwd_filter_src_y(XW,YW,il_lo[r][c][RW].fwd);
        assign hr_li[r][0].rev = `bsg_manycore_link_sif_rev_filter_dest_y(XW,YW,il_lo[r][c][RW].rev);
        assign il_li[r][c][RW].fwd = `bsg_manycore_ruche_x_link_fwd_inject_src_y(XW,YW,hr_lo[r][0].fwd,Y);
        assign il_li[r][c][RW].rev = `bsg_manycore_ruche_x_link_rev_inject_dest_y(XW,YW,hr_lo[r][0].rev,Y);
      end else begin: rw_               // passes over the west tunnel router
`ifdef BREAK_XPASS
        assign hpass_li[r][0][0] = '0;
`else
        assign hpass_li[r][0][0].fwd = `bsg_manycore_link_sif_fwd_filter_src_y(XW,YW,il_lo[r][c][RW].fwd);
        assign hpass_li[r][0][0].rev = `bsg_manycore_link_sif_rev_filter_dest_y(XW,YW,il_lo[r][c][RW].rev);
`endif
        assign il_li[r][c][RW].fwd = `bsg_manycore_ruche_x_link_fwd_inject_src_y(XW,YW,hpass_lo[r][0][0].fwd,Y);
        assign il_li[r][c][RW].rev = `bsg_manycore_ruche_x_link_rev_inject_dest_y(XW,YW,hpass_lo[r][0][0].rev,Y);
      end

      // ruche E: the output of column c lands on column c+2
      if (c <= COLS-3) begin: re_
        assign il_li[r][c][RE] = il_lo[r][c+2][RW];
      end else if (c == COLS-2) begin: re_   // lands on the east tunnel router
        assign hr_li[r][1].fwd = `bsg_manycore_link_sif_fwd_filter_src_y(XW,YW,il_lo[r][c][RE].fwd);
        assign hr_li[r][1].rev = `bsg_manycore_link_sif_rev_filter_dest_y(XW,YW,il_lo[r][c][RE].rev);
        assign il_li[r][c][RE].fwd = `bsg_manycore_ruche_x_link_fwd_inject_src_y(XW,YW,hr_lo[r][1].fwd,Y);
        assign il_li[r][c][RE].rev = `bsg_manycore_ruche_x_link_rev_inject_dest_y(XW,YW,hr_lo[r][1].rev,Y);
      end else begin: re_                    // passes over the east tunnel router
`ifdef BREAK_XPASS
        assign hpass_li[r][1][0] = '0;
`else
        assign hpass_li[r][1][0].fwd = `bsg_manycore_link_sif_fwd_filter_src_y(XW,YW,il_lo[r][c][RE].fwd);
        assign hpass_li[r][1][0].rev = `bsg_manycore_link_sif_rev_filter_dest_y(XW,YW,il_lo[r][c][RE].rev);
`endif
        assign il_li[r][c][RE].fwd = `bsg_manycore_ruche_x_link_fwd_inject_src_y(XW,YW,hpass_lo[r][1][0].fwd,Y);
        assign il_li[r][c][RE].rev = `bsg_manycore_ruche_x_link_rev_inject_dest_y(XW,YW,hpass_lo[r][1][0].rev,Y);
      end

      // ---- Y ----
      if (r > 0) begin: ln_
        assign il_li[r][c][N] = il_lo[r-1][c][S];
      end else begin: ln_
        assign il_li[r][c][N] = vpod_lo[c][0];
        assign vpod_li[c][0]  = il_lo[r][c][N];
      end
      if (r < ROWS-1) begin: ls_
        assign il_li[r][c][S] = il_lo[r+1][c][N];
      end else if (HAS_S) begin: ls_
        assign il_li[r][c][S] = vpod_lo[c][1];
        assign vpod_li[c][1]  = il_lo[r][c][S];
      end else begin: ls_
        assign il_li[r][c][S] = '0;
        always @(negedge clk_i) if (!reset_i && (il_lo[r][c][S].fwd.v || il_lo[r][c][S].rev.v))
          $error("%s (%0d,%0d) sent off the bottom", NAME, X, Y);
      end

      // ruche N: the output of row r lands on row r-2
      if (r >= 2) begin: rn_
        assign il_li[r][c][RN] = il_lo[r-2][c][RS];
      end else if (r == 1) begin: rn_   // lands on the north tunnel router
        assign vr_li[c][0].fwd = `bsg_manycore_link_sif_fwd_filter_dest_x(XW,il_lo[r][c][RN].fwd);
        assign vr_li[c][0].rev = il_lo[r][c][RN].rev;
        assign il_li[r][c][RN].fwd = `bsg_manycore_ruche_y_link_fwd_inject_dest_x(XW,vr_lo[c][0].fwd,X);
        assign il_li[r][c][RN].rev = vr_lo[c][0].rev;
      end else begin: rn_               // passes over the north tunnel router
`ifdef BREAK_YPASS
        assign vpass_li[c][0][0] = '0;
`else
        assign vpass_li[c][0][0].fwd = `bsg_manycore_link_sif_fwd_filter_dest_x(XW,il_lo[r][c][RN].fwd);
        assign vpass_li[c][0][0].rev = il_lo[r][c][RN].rev;
`endif
        assign il_li[r][c][RN].fwd = `bsg_manycore_ruche_y_link_fwd_inject_dest_x(XW,vpass_lo[c][0][0].fwd,X);
        assign il_li[r][c][RN].rev = vpass_lo[c][0][0].rev;
      end

      // ruche S: the output of row r lands on row r+2
      if (r + 2 <= ROWS-1) begin: rs_
        assign il_li[r][c][RS] = il_lo[r+2][c][RN];
      end else if (!HAS_S) begin: rs_
        assign il_li[r][c][RS] = '0;
        always @(negedge clk_i) if (!reset_i && (il_lo[r][c][RS].fwd.v || il_lo[r][c][RS].rev.v))
          $error("%s (%0d,%0d) sent off the bottom on ruche", NAME, X, Y);
      end else if (r + 2 == ROWS) begin: rs_   // lands on the south tunnel router
        assign vr_li[c][1].fwd = `bsg_manycore_link_sif_fwd_filter_dest_x(XW,il_lo[r][c][RS].fwd);
        assign vr_li[c][1].rev = il_lo[r][c][RS].rev;
        assign il_li[r][c][RS].fwd = `bsg_manycore_ruche_y_link_fwd_inject_dest_x(XW,vr_lo[c][1].fwd,X);
        assign il_li[r][c][RS].rev = vr_lo[c][1].rev;
      end else begin: rs_                      // passes over the south tunnel router
`ifdef BREAK_YPASS
        assign vpass_li[c][1][0] = '0;
`else
        assign vpass_li[c][1][0].fwd = `bsg_manycore_link_sif_fwd_filter_dest_x(XW,il_lo[r][c][RS].fwd);
        assign vpass_li[c][1][0].rev = il_lo[r][c][RS].rev;
`endif
        assign il_li[r][c][RS].fwd = `bsg_manycore_ruche_y_link_fwd_inject_dest_x(XW,vpass_lo[c][1][0].fwd,X);
        assign il_li[r][c][RS].rev = vpass_lo[c][1][0].rev;
      end
    end
  end


  // ------------------------------------------------------------------
  // hor tunnel routers, one at each end of every row
  for (genvar r = 0; r < ROWS; r++) begin: g_h
    for (genvar e = 0; e < 2; e++) begin: g_e
      localparam logic [YW-1:0] Y = YW'(Y0 + r);
      localparam logic [XW-1:0] X = XW'(e ? (X0 + COLS) : (X0 - 1));

      bsg_manycore_hor_tunnel_router #(
        .addr_width_p(AW), .data_width_p(DW), .x_cord_width_p(XW), .y_cord_width_p(YW)
        ,.ruche_factor_X_p(R), .west_edge_p(e == 0)
      ) tr (
        .clk_i(clk_i), .reset_i(reset_i)
        ,.inner_edge_i(e ? inner_e_i : inner_w_i)
        ,.pod_link_sif_i(hpod_li[r][e]), .pod_link_sif_o(hpod_lo[r][e])
        ,.pod_ruche_link_i(hr_li[r][e]), .pod_ruche_link_o(hr_lo[r][e])
        ,.pass_ruche_link_i(hpass_li[r][e]), .pass_ruche_link_o(hpass_lo[r][e])
        ,.ver_link_sif_i(hver_li[r][e]), .ver_link_sif_o(hver_lo[r][e])
        ,.tunnel_link_sif_i(htun_li[r][e]), .tunnel_link_sif_o(htun_lo[r][e])
        ,.global_x_i(X), .global_y_i(Y)
      );

      // edge-column chain; its ends leave the block
      if (r > 0) begin: cn_
        assign hver_li[r][e][N] = hver_lo[r-1][e][S];
      end else begin: cn_
        assign hver_li[r][e][N] = chain_n_i[e];
        assign chain_n_o[e]     = hver_lo[r][e][N];
      end
      if (r < ROWS-1) begin: cs_
        assign hver_li[r][e][S] = hver_lo[r+1][e][N];
      end else begin: cs_
        assign hver_li[r][e][S] = chain_s_i[e];
        assign chain_s_o[e]     = hver_lo[r][e][S];
      end

      always @(posedge clk_i) if (!reset_i) begin
        for (int k = 0; k < 6; k++) begin
          if (tr.fwd_merge_v_li[k] & tr.fwd_merge_yumi_lo[k]) hcnt[r][e][0][k]++;
          if (tr.rev_merge_v_li[k] & tr.rev_merge_yumi_lo[k]) hcnt[r][e][1][k]++;
        end
        for (int d = N; d <= S; d++) begin
          if (hver_lo[r][e][d].fwd.v & hver_li[r][e][d].fwd.ready_and_rev) hchain[r][e]++;
          if (hver_lo[r][e][d].rev.v & hver_li[r][e][d].rev.ready_and_rev) hchain[r][e]++;
        end
      end
    end

    assign w_tun_o[r] = htun_lo[r][0];
    assign htun_li[r][0] = w_tun_i[r];
    assign e_tun_o[r] = htun_lo[r][1];
    assign htun_li[r][1] = e_tun_i[r];
  end


  // ------------------------------------------------------------------
  // ver tunnel routers, one at each end of every column
  for (genvar c = 0; c < COLS; c++) begin: g_v
    for (genvar v = 0; v < 2; v++) begin: g_vv
      localparam logic [XW-1:0] X = XW'(X0 + c);
      localparam logic [YW-1:0] Y = YW'(v ? (Y0 + ROWS) : (Y0 - 1));

      if (v == 0 || HAS_S) begin: rt
        bsg_manycore_ver_tunnel_router #(
          .addr_width_p(AW), .data_width_p(DW), .x_cord_width_p(XW), .y_cord_width_p(YW)
          ,.ruche_factor_X_p(R), .ruche_factor_Y_p(R), .north_edge_p(v == 0)
        ) tr (
          .clk_i(clk_i), .reset_i(reset_i)
          ,.pod_link_sif_i(vpod_li[c][v]), .pod_link_sif_o(vpod_lo[c][v])
          ,.pod_ruche_link_i(vr_li[c][v]), .pod_ruche_link_o(vr_lo[c][v])
          ,.pass_ruche_link_i(vpass_li[c][v]), .pass_ruche_link_o(vpass_lo[c][v])
          ,.tunnel_link_sif_i(vtun_li[c][v]), .tunnel_link_sif_o(vtun_lo[c][v])
          ,.global_x_i(X), .global_y_i(Y)
        );

        always @(posedge clk_i) if (!reset_i) begin
          for (int k = 0; k < 6; k++) begin
            if (tr.fwd_merge_v_li[k] & tr.fwd_merge_yumi_lo[k]) vcnt[c][v][0][k]++;
            if (tr.rev_merge_v_li[k] & tr.rev_merge_yumi_lo[k]) vcnt[c][v][1][k]++;
          end
        end
      end else begin: rt
        assign vpod_lo[c][v]  = '0;
        assign vr_lo[c][v]    = '0;
        assign vpass_lo[c][v] = '0;
        assign vtun_lo[c][v]  = '0;
        assign vpod_li[c][v]  = '0;
        assign vr_li[c][v]    = '0;
        assign vpass_li[c][v] = '0;
      end
    end

    assign n_tun_o[c] = vtun_lo[c][0];
    assign vtun_li[c][0] = n_tun_i[c];
    assign s_tun_o[c] = vtun_lo[c][1];
    assign vtun_li[c][1] = s_tun_i[c];
  end


  // ------------------------------------------------------------------
  // status
  assign done_o = &done;

  always_comb begin
    bad_o = 0;
    for (int i = 0; i < ROWS*COLS; i++)
      bad_o += ep_err[i] + ((req_rcvd[i] != NUM_EP-1) ? 1 : 0) + (done[i] ? 0 : 1);
  end

  always @(posedge clk_i) if (report_i)
    for (int i = 0; i < ROWS*COLS; i++)
      if (req_rcvd[i] != NUM_EP-1 || !done[i])
        $display("%s ep %0d (%0d,%0d): %0d requests received (expected %0d), all responses=%0d",
                 NAME, ID0 + i, X0 + i % COLS, Y0 + i / COLS, req_rcvd[i], NUM_EP-1, done[i]);

  final begin
    int s [2][6];
    int ch;
    for (int e = 0; e < 2; e++) begin
      for (int n = 0; n < 2; n++) for (int k = 0; k < 6; k++) s[n][k] = 0;
      ch = 0;
      for (int r = 0; r < ROWS; r++) begin
        ch += hchain[r][e];
        for (int n = 0; n < 2; n++) for (int k = 0; k < 6; k++) s[n][k] += hcnt[r][e][n][k];
      end
      $display("%s %s edge, %0d hor routers (%s): fwd P=%0d out=%0d outR=%0d N=%0d S=%0d pass=%0d | rev P=%0d out=%0d outR=%0d N=%0d S=%0d pass=%0d | chain=%0d",
               NAME, e ? "E" : "W", ROWS, (e ? inner_e_i : inner_w_i) ? "inner" : "outer",
               s[0][0], s[0][1], s[0][2], s[0][3], s[0][4], s[0][5],
               s[1][0], s[1][1], s[1][2], s[1][3], s[1][4], s[1][5], ch);
    end
    for (int v = 0; v < 2; v++) begin
      if (v == 1 && !HAS_S) continue;
      for (int n = 0; n < 2; n++) for (int k = 0; k < 6; k++) s[n][k] = 0;
      for (int c = 0; c < COLS; c++)
        for (int n = 0; n < 2; n++) for (int k = 0; k < 6; k++) s[n][k] += vcnt[c][v][n][k];
      $display("%s %s edge, %0d ver routers:          fwd P=%0d out=%0d outR=%0d W=%0d E=%0d pass=%0d | rev P=%0d out=%0d outR=%0d W=%0d E=%0d pass=%0d",
               NAME, v ? "S" : "N", COLS,
               s[0][0], s[0][1], s[0][2], s[0][3], s[0][4], s[0][5],
               s[1][0], s[1][1], s[1][2], s[1][3], s[1][4], s[1][5]);
    end
  end

endmodule
