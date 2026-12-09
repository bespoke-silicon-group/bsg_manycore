/**
 *    bsg_manycore_io_router_ruche_y.sv
 *
 *    Host I/O row router for arrays with ruche Y.
 *
 *    Requests are routed XY, and their Y leg ends on a ruche link whenever the
 *    remaining distance is at least the ruche factor, so packets addressed to
 *    the I/O row below the array arrive on the router's RN input. This router
 *    accepts them and otherwise behaves like the mesh I/O router: W/E/N links
 *    are local, and S, RW, RE and RS are stubbed because nothing lies south of
 *    the I/O row and it has no ruche X links.
 *
 *    Ruche stage 0 connects to the RN/RS ports and later stages feed through,
 *    as in bsg_manycore_tile_vcache. The north ruche links connect directly to
 *    the array's (already rotated) south ruche links; the caller rotates the
 *    south ones and terminates them.
 */

`include "bsg_manycore_defines.svh"

module bsg_manycore_io_router_ruche_y
  import bsg_noc_pkg::*;
  import bsg_manycore_pkg::*;
  #(`BSG_INV_PARAM(addr_width_p)
    , `BSG_INV_PARAM(data_width_p)
    , `BSG_INV_PARAM(x_cord_width_p)
    , `BSG_INV_PARAM(y_cord_width_p)
    , `BSG_INV_PARAM(ruche_factor_Y_p)

    , localparam dims_lp = 4
    , dirs_lp = 2*dims_lp

    , manycore_link_sif_width_lp =
      `bsg_manycore_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
    , manycore_row_link_sif_width_lp =
      `bsg_manycore_row_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
  )
  (
    input clk_i
    , input reset_i

    // local row links
    , input  [E:W][manycore_row_link_sif_width_lp-1:0] row_links_sif_i
    , output [E:W][manycore_row_link_sif_width_lp-1:0] row_links_sif_o

    // local column links; S is stubbed
    , input  [S:N][manycore_link_sif_width_lp-1:0] col_links_sif_i
    , output [S:N][manycore_link_sif_width_lp-1:0] col_links_sif_o

    // ruche links, by stage
    , input  [ruche_factor_Y_p-1:0][S:N][manycore_link_sif_width_lp-1:0] ver_ruche_link_i
    , output [ruche_factor_Y_p-1:0][S:N][manycore_link_sif_width_lp-1:0] ver_ruche_link_o

    , input  [manycore_link_sif_width_lp-1:0] proc_link_sif_i
    , output [manycore_link_sif_width_lp-1:0] proc_link_sif_o

    , input [x_cord_width_p-1:0] global_x_i
    , input [y_cord_width_p-1:0] global_y_i
  );

  `declare_bsg_manycore_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  `declare_bsg_manycore_row_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);

  // router row links {re,rw,e,w} and column links {rs,rn,s,n}
  bsg_manycore_row_link_sif_s [3:0] row_link_sif_li, row_link_sif_lo;
  bsg_manycore_link_sif_s [3:0] col_link_sif_li, col_link_sif_lo;

  // Same P-port credit/FIFO settings as the mesh I/O router, extended to nine
  // directions (index 0 is P).
  localparam rev_use_credits_lp = 9'b000000001;
  localparam int rev_fifo_els_lp[dirs_lp:0] = '{2,2,2,2,2,2,2,2,3};

  bsg_manycore_mesh_node #(
    .x_cord_width_p(x_cord_width_p)
    ,.y_cord_width_p(y_cord_width_p)
    ,.data_width_p(data_width_p)
    ,.addr_width_p(addr_width_p)
    ,.dims_p(dims_lp)
    ,.ruche_factor_Y_p(ruche_factor_Y_p)
    // stub {RS,RN,RE,RW,S,N,E,W} = RS, RE, RW, S
    ,.stub_p(8'b10111000)
    ,.fwd_fifo_els_p('{default:2})
    ,.rev_use_credits_p(rev_use_credits_lp)
    ,.rev_fifo_els_p(rev_fifo_els_lp)
  ) rtr (
    .clk_i(clk_i)
    ,.reset_i(reset_i)
    ,.row_links_sif_i(row_link_sif_li)
    ,.row_links_sif_o(row_link_sif_lo)
    ,.col_links_sif_i(col_link_sif_li)
    ,.col_links_sif_o(col_link_sif_lo)
    ,.proc_link_sif_i(proc_link_sif_i)
    ,.proc_link_sif_o(proc_link_sif_o)
    ,.global_x_i(global_x_i)
    ,.global_y_i(global_y_i)
  );

  // W, E; RW and RE are stubbed
  assign row_link_sif_li[1:0] = row_links_sif_i;
  assign row_links_sif_o = row_link_sif_lo[1:0];
  assign row_link_sif_li[3:2] = '0;

  // N, S
  assign col_link_sif_li[1:0] = col_links_sif_i;
  assign col_links_sif_o = col_link_sif_lo[1:0];

  // ruche stage 0 ends at RN/RS
  assign col_link_sif_li[2] = ver_ruche_link_i[0][N];
  assign col_link_sif_li[3] = ver_ruche_link_i[0][S];
  assign ver_ruche_link_o[0][N] = col_link_sif_lo[2];
  assign ver_ruche_link_o[0][S] = col_link_sif_lo[3];

  // ruche links that pass through
  for (genvar i = 1; i < ruche_factor_Y_p; i++) begin: ry_feedthrough
    assign ver_ruche_link_o[i][N] = ver_ruche_link_i[i][S];
    assign ver_ruche_link_o[i][S] = ver_ruche_link_i[i][N];
  end

  // synopsys translate_off
  initial begin
    assert(ruche_factor_Y_p >= 2)
      else $fatal(1, "bsg_manycore_io_router_ruche_y requires ruche_factor_Y_p >= 2.");
  end
  // synopsys translate_on

endmodule

`BSG_ABSTRACT_MODULE(bsg_manycore_io_router_ruche_y)
