// 2x2 pods + DMA block, each a tunnel_tb_block with tunnel routers on every
// side, joined only through tunnels and edge-column corner links (each of
// which stands in for one SDR link).
//
//              (N tunnels tied off)
//   acc W | TL  <inner>  TR | acc E        hor: inner pairs back to back,
//         |  v            v |                   outer to accelerators
//   acc W | BL  <inner>  BR | acc E        ver: TL-S <-> BL-N, TR-S <-> BR-N
//         |  v            v |                   (coordinate gap between them)
//         |      DMA        |                   BL-S/BR-S <-> DMA-N
//   (DMA hor tunnels tied; outer edge columns chain TL->BL->DMA, TR->BR->DMA)
`include "bsg_manycore_defines.svh"

module test_bsg_manycore_tunnel_routers;
  import bsg_noc_pkg::*;
  import bsg_mesh_router_pkg::*;
  import bsg_manycore_pkg::*;
  import tunnel_tb_pkg::*;

  `declare_bsg_manycore_link_sif_s(AW,DW,XW,YW);

  logic clk, reset, report;
  initial begin clk = 0; forever #5 clk = ~clk; end

  // pods [k][pc]
  bsg_manycore_link_sif_s [1:0][1:0][POD_ROWS-1:0] pw_li, pw_lo, pe_li, pe_lo;
  bsg_manycore_link_sif_s [1:0][1:0][POD_COLS-1:0] pn_li, pn_lo, ps_li, ps_lo;
  bsg_manycore_link_sif_s [1:0][1:0][1:0]          pcn_li, pcn_lo, pcs_li, pcs_lo;
  logic [1:0][1:0] pdone;
  int pbad [2][2];

  // DMA block
  bsg_manycore_link_sif_s [DMA_ROWS-1:0] dw_li, dw_lo, de_li, de_lo;
  bsg_manycore_link_sif_s [DMA_COLS-1:0] dn_li, dn_lo, ds_li, ds_lo;
  bsg_manycore_link_sif_s [1:0]          dcn_li, dcn_lo, dcs_li, dcs_lo;
  logic ddone;
  int dbad;

  // accelerators [side][k][r]
  bsg_manycore_link_sif_s [1:0][1:0][POD_ROWS-1:0] acc_li, acc_lo;
  logic [1:0][1:0][POD_ROWS-1:0] adone;
  int areq [2][2][POD_ROWS];
  int aerr [2][2][POD_ROWS];


  for (genvar k = 0; k < 2; k++) begin: g_k
    for (genvar pc = 0; pc < 2; pc++) begin: g_pc
      tunnel_tb_block #(
        .ROWS(POD_ROWS), .COLS(POD_COLS)
        ,.X0(POD_X0 + POD_COLS*pc), .Y0(POD_Y0 + POD_PITCH_Y*k)
        ,.ID0(pod_id0(k, pc)), .HAS_S(1)
        ,.NAME(k == 0 ? (pc == 0 ? "TL" : "TR") : (pc == 0 ? "BL" : "BR"))
      ) pod (
        .clk_i(clk), .reset_i(reset), .report_i(report)
        ,.inner_w_i(pc == 1), .inner_e_i(pc == 0)
        ,.w_tun_i(pw_li[k][pc]), .w_tun_o(pw_lo[k][pc])
        ,.e_tun_i(pe_li[k][pc]), .e_tun_o(pe_lo[k][pc])
        ,.n_tun_i(pn_li[k][pc]), .n_tun_o(pn_lo[k][pc])
        ,.s_tun_i(ps_li[k][pc]), .s_tun_o(ps_lo[k][pc])
        ,.chain_n_i(pcn_li[k][pc]), .chain_n_o(pcn_lo[k][pc])
        ,.chain_s_i(pcs_li[k][pc]), .chain_s_o(pcs_lo[k][pc])
        ,.done_o(pdone[k][pc]), .bad_o(pbad[k][pc])
      );
    end

    // hor: inner pair back to back, outer tunnels to accelerators
    assign pe_li[k][0] = pw_lo[k][1];
    assign pw_li[k][1] = pe_lo[k][0];
    assign pw_li[k][0] = acc_lo[0][k];
    assign acc_li[0][k] = pw_lo[k][0];
    assign pe_li[k][1] = acc_lo[1][k];
    assign acc_li[1][k] = pe_lo[k][1];

    // inner edge columns: chain unused (strap)
    assign pcn_li[k][0][1] = '0;
    assign pcs_li[k][0][1] = '0;
    assign pcn_li[k][1][0] = '0;
    assign pcs_li[k][1][0] = '0;
  end

  tunnel_tb_block #(
    .ROWS(DMA_ROWS), .COLS(DMA_COLS), .X0(DMA_X0), .Y0(DMA_Y0)
    ,.ID0(DMA_ID0), .HAS_S(0), .NAME("DMA")
  ) dma (
    .clk_i(clk), .reset_i(reset), .report_i(report)
    ,.inner_w_i(1'b0), .inner_e_i(1'b0)
    ,.w_tun_i(dw_li), .w_tun_o(dw_lo)
    ,.e_tun_i(de_li), .e_tun_o(de_lo)
    ,.n_tun_i(dn_li), .n_tun_o(dn_lo)
    ,.s_tun_i(ds_li), .s_tun_o(ds_lo)
    ,.chain_n_i(dcn_li), .chain_n_o(dcn_lo)
    ,.chain_s_i(dcs_li), .chain_s_o(dcs_lo)
    ,.done_o(ddone), .bad_o(dbad)
  );
  assign dw_li = '0;
  assign de_li = '0;
  assign ds_li = '0;

  // ver tunnels
  for (genvar pc = 0; pc < 2; pc++) begin: g_vt
    assign pn_li[0][pc] = '0;
    assign ps_li[0][pc] = pn_lo[1][pc];
    assign pn_li[1][pc] = ps_lo[0][pc];
    assign ps_li[1][pc] = dn_lo[pc*POD_COLS +: POD_COLS];
    assign dn_li[pc*POD_COLS +: POD_COLS] = ps_lo[1][pc];
  end

  // outer edge-column chains: TL-W -> BL-W -> DMA-W and TR-E -> BR-E -> DMA-E
  for (genvar e = 0; e < 2; e++) begin: g_ch
    assign pcn_li[0][e][e] = '0;
    assign pcs_li[0][e][e] = pcn_lo[1][e][e];
    assign pcn_li[1][e][e] = pcs_lo[0][e][e];
    assign pcs_li[1][e][e] = dcn_lo[e];
    assign dcn_li[e]       = pcs_lo[1][e][e];
    assign dcs_li[e]       = '0;
  end

  // accelerators
  for (genvar sd = 0; sd < 2; sd++) begin: g_as
    for (genvar k = 0; k < 2; k++) begin: g_ak
      for (genvar r = 0; r < POD_ROWS; r++) begin: g_ar
        localparam int id = ACC_ID0 + sd*2*POD_ROWS + k*POD_ROWS + r;
        tunnel_tb_ep #(.my_id_p(id)) ep (
          .clk_i(clk), .reset_i(reset)
          ,.link_sif_i(acc_li[sd][k][r]), .link_sif_o(acc_lo[sd][k][r])
          ,.done_o(adone[sd][k][r]), .req_rcvd_o(areq[sd][k][r]), .err_o(aerr[sd][k][r])
        );
        initial assert (ep_x(id) == (sd ? ACC_X_E : ACC_X_W) && ep_y(id) == POD_Y0 + POD_PITCH_Y*k + r)
          else $fatal(1, "accelerator %0d coordinates do not match its tunnel", id);
      end
    end
  end


  // nothing may leave through a tied-off tunnel or chain end
  function automatic bit busy(bsg_manycore_link_sif_s l);
    return l.fwd.v | l.rev.v;
  endfunction

  always @(negedge clk) if (!reset) begin
    for (int pc = 0; pc < 2; pc++)
      for (int c = 0; c < POD_COLS; c++)
        if (busy(pn_lo[0][pc][c])) $error("packet out of the top N tunnel, pod col %0d col %0d", pc, c);
    for (int r = 0; r < DMA_ROWS; r++)
      if (busy(dw_lo[r]) | busy(de_lo[r])) $error("packet out of a DMA hor tunnel, row %0d", r);
    for (int e = 0; e < 2; e++) begin
      if (busy(pcn_lo[0][e][e])) $error("packet off the top of outer edge column %0d", e);
      if (busy(dcs_lo[e]))       $error("packet off the bottom of outer edge column %0d", e);
    end
    for (int k = 0; k < 2; k++)
      if (busy(pcn_lo[k][0][1]) | busy(pcs_lo[k][0][1]) | busy(pcn_lo[k][1][0]) | busy(pcs_lo[k][1][0]))
        $error("packet on an inner edge-column chain end, pod row %0d", k);
  end

  // corner-link transfers (outer edge-column chains crossing block boundaries)
  int corner [2][2];   // [side][0 pod-pod / 1 pod-DMA]
  always @(posedge clk) if (!reset)
    for (int e = 0; e < 2; e++) begin
      corner[e][0] += (pcs_lo[0][e][e].fwd.v & pcs_li[0][e][e].fwd.ready_and_rev)
                    + (pcs_lo[0][e][e].rev.v & pcs_li[0][e][e].rev.ready_and_rev)
                    + (pcn_lo[1][e][e].fwd.v & pcn_li[1][e][e].fwd.ready_and_rev)
                    + (pcn_lo[1][e][e].rev.v & pcn_li[1][e][e].rev.ready_and_rev);
      corner[e][1] += (pcs_lo[1][e][e].fwd.v & pcs_li[1][e][e].fwd.ready_and_rev)
                    + (pcs_lo[1][e][e].rev.v & pcs_li[1][e][e].rev.ready_and_rev)
                    + (dcn_lo[e].fwd.v & dcn_li[e].fwd.ready_and_rev)
                    + (dcn_lo[e].rev.v & dcn_li[e].rev.ready_and_rev);
    end
  final $display("corner links: west pod-pod=%0d pod-DMA=%0d | east pod-pod=%0d pod-DMA=%0d",
                 corner[0][0], corner[0][1], corner[1][0], corner[1][1]);


  initial begin
    int cyc, bad;
    report = 0;
    reset = 1;
    repeat (10) @(posedge clk);
    reset = 0;
    for (cyc = 0; cyc < 200000 && !((&pdone) & ddone & (&adone)); cyc++) @(posedge clk);
    repeat (50) @(posedge clk);

    bad = dbad;
    for (int k = 0; k < 2; k++) for (int pc = 0; pc < 2; pc++) bad += pbad[k][pc];
    for (int sd = 0; sd < 2; sd++) for (int k = 0; k < 2; k++) for (int r = 0; r < POD_ROWS; r++) begin
      bad += aerr[sd][k][r] + ((areq[sd][k][r] != NUM_EP-1) ? 1 : 0) + (adone[sd][k][r] ? 0 : 1);
      if (areq[sd][k][r] != NUM_EP-1 || !adone[sd][k][r])
        $display("accelerator side %0d pod row %0d row %0d: %0d requests received, all responses=%0d",
                 sd, k, r, areq[sd][k][r], adone[sd][k][r]);
    end
    report = 1;
    @(posedge clk);
    @(posedge clk);
    report = 0;

    if (bad == 0 && (&pdone) && ddone && (&adone))
      $display("PASS: %0d endpoints, %0d requests + %0d responses delivered in %0d cycles",
               NUM_EP, NUM_EP*(NUM_EP-1), NUM_EP*(NUM_EP-1), cyc);
    else
      $fatal(1, "FAIL: %0d problems, cycles=%0d", bad, cyc);
    $finish;
  end

endmodule
