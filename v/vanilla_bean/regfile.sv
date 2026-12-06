/**
 *    regfile.v
 *
 *    register file
 *
 *    use harden_p to choose between synthesized and hardened version.
 *
 *    @author tommy
 */

`include "bsg_defines.sv"

module regfile
  #(`BSG_INV_PARAM(width_p)
    , `BSG_INV_PARAM(els_p)
    , `BSG_INV_PARAM(num_rs_p)
    , `BSG_INV_PARAM(x0_tied_to_zero_p)
    , num_ws_p=1
    , harden_p=0

    , localparam addr_width_lp=`BSG_SAFE_CLOG2(els_p)
  )
  (
    input clk_i
    , input reset_i

    , input [num_ws_p-1:0] w_v_i
    , input [num_ws_p-1:0][addr_width_lp-1:0] w_addr_i
    , input [num_ws_p-1:0][width_p-1:0] w_data_i
    
    , input [num_rs_p-1:0] r_v_i
    , input [num_rs_p-1:0][addr_width_lp-1:0] r_addr_i
    , output logic [num_rs_p-1:0][width_p-1:0] r_data_o
  );


  if (harden_p) begin: hard
    // The hardened regfile has one write port: stop at elaboration, in simulation and in
    // synthesis, rather than build a regfile that drops the writes of the other ports.
    if (num_ws_p != 1) begin: one_write_port
      $fatal(1, "regfile: the hardened regfile has one write port; this configuration needs regfile_synth.");
    end
`ifndef BSG_HIDE_FROM_SYNTHESIS
    initial assert(num_ws_p == 1) else $fatal(1, "The hardened regfile has one write port.");
`endif
    regfile_hard #(
      .width_p(width_p)
      ,.els_p(els_p)
      ,.num_rs_p(num_rs_p)
      ,.x0_tied_to_zero_p(x0_tied_to_zero_p)
    ) rf (
      .clk_i(clk_i)
      ,.reset_i(reset_i)
      ,.w_v_i(w_v_i[0])
      ,.w_addr_i(w_addr_i[0])
      ,.w_data_i(w_data_i[0])
      ,.r_v_i(r_v_i)
      ,.r_addr_i(r_addr_i)
      ,.r_data_o(r_data_o)
    );
  end
  else begin: synth
    regfile_synth #(
      .width_p(width_p)
      ,.els_p(els_p)
      ,.num_rs_p(num_rs_p)
      ,.num_ws_p(num_ws_p)
      ,.x0_tied_to_zero_p(x0_tied_to_zero_p)
    ) rf (.*);
  end



endmodule

`BSG_ABSTRACT_MODULE(regfile)
