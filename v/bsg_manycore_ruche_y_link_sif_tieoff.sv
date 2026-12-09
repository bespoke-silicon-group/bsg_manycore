/**
 *    bsg_manycore_ruche_y_link_sif_tieoff.sv
 *
 *    Terminates a vertical ruche link at the north or south edge, with the
 *    polarity of an idle link at its ruche stage (bsg_ruche_buffer inverts
 *    some stages). In simulation, reports a packet that arrives.
 */

`include "bsg_manycore_defines.svh"

module bsg_manycore_ruche_y_link_sif_tieoff
  import bsg_manycore_pkg::*;
  #(`BSG_INV_PARAM(addr_width_p)
    , `BSG_INV_PARAM(data_width_p)
    , `BSG_INV_PARAM(x_cord_width_p)
    , `BSG_INV_PARAM(y_cord_width_p)
    , `BSG_INV_PARAM(ruche_factor_Y_p)
    , `BSG_INV_PARAM(ruche_stage_p)
    , `BSG_INV_PARAM(bit north_not_south_p)

    , localparam bit factor_even_lp = (ruche_factor_Y_p % 2 == 0)
    , stage_even_lp = (ruche_stage_p % 2 == 0)
    , invert_output_lp = (ruche_stage_p > 0)
        & (factor_even_lp ? ~stage_even_lp
          : (north_not_south_p ? stage_even_lp : ~stage_even_lp))
    , invert_input_lp = (ruche_stage_p > 0)
        & (factor_even_lp ? ~stage_even_lp
          : (north_not_south_p ? ~stage_even_lp : stage_even_lp))
    , localparam link_sif_width_lp =
      `bsg_manycore_link_sif_width(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p)
  )
  (
    input clk_i
    , input reset_i
    , input [link_sif_width_lp-1:0] link_sif_i
    , output [link_sif_width_lp-1:0] link_sif_o
  );

  `declare_bsg_manycore_link_sif_s(addr_width_p,data_width_p,x_cord_width_p,y_cord_width_p);
  bsg_manycore_link_sif_s link_sif_in;
  assign link_sif_in = link_sif_i;
  assign link_sif_o = invert_output_lp ? '1 : '0;

  // synopsys translate_off
  // Pod resets come from bsg_tag and are low (2-state) or X (4-state) until
  // tag programming asserts them, while the routers out of reset drive garbage.
  // Only check once reset has been asserted.
  logic reset_seen_r = 1'b0;
  always_ff @(posedge clk_i)
    if (reset_i === 1'b1)
      reset_seen_r <= 1'b1;

  always_ff @(negedge clk_i) begin
    if (reset_seen_r && (reset_i === 1'b0)) begin
      if (invert_input_lp ^ link_sif_in.fwd.v)
        $error("[BSG_ERROR] Errant forward packet at Y ruche boundary (north=%0d, stage=%0d).",
               north_not_south_p, ruche_stage_p);
      if (invert_input_lp ^ link_sif_in.rev.v)
        $error("[BSG_ERROR] Errant reverse packet at Y ruche boundary (north=%0d, stage=%0d).",
               north_not_south_p, ruche_stage_p);
    end
  end
  // synopsys translate_on

endmodule

`BSG_ABSTRACT_MODULE(bsg_manycore_ruche_y_link_sif_tieoff)
