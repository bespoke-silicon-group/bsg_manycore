// Unit test of regfile with two write ports (num_ws_p = 2), as dual issue level 2 builds the FP
// register file: every combination of the two write enables and the two write addresses (4,096),
// read back on three read ports in the next cycle, with x0 tied to zero and not. When both ports
// write one register in a cycle, the first port (index 0) wins.

module regfile_check #(parameter x0_tied_to_zero_p = 0)
  (input clk, output logic done, output int errors, output int checks);

  localparam width_lp = 33, els_lp = 32, rs_lp = 3, ws_lp = 2;
  logic [ws_lp-1:0] w_v;
  logic [ws_lp-1:0][4:0] w_addr;
  logic [ws_lp-1:0][width_lp-1:0] w_data;
  logic [rs_lp-1:0] r_v;
  logic [rs_lp-1:0][4:0] r_addr;
  logic [rs_lp-1:0][width_lp-1:0] r_data;

  regfile #(
    .width_p(width_lp)
    ,.els_p(els_lp)
    ,.num_rs_p(rs_lp)
    ,.num_ws_p(ws_lp)
    ,.x0_tied_to_zero_p(x0_tied_to_zero_p)
  ) dut (
    .clk_i(clk)
    ,.reset_i(1'b0)
    ,.w_v_i(w_v)
    ,.w_addr_i(w_addr)
    ,.w_data_i(w_data)
    ,.r_v_i(r_v)
    ,.r_addr_i(r_addr)
    ,.r_data_o(r_data)
  );

  logic [width_lp-1:0] model [els_lp];

  function automatic logic [width_lp-1:0] value_of(input int a);
    return (x0_tied_to_zero_p != 0 && a == 0) ? '0 : model[a];
  endfunction

  function automatic logic [width_lp-1:0] random_word();
    logic [63:0] w = {$urandom, $urandom};
    return w[width_lp-1:0];
  endfunction

  initial begin
    done = 1'b0; errors = 0; checks = 0;
    w_v = '0; r_v = '0; w_addr = '0; w_data = '0; r_addr = '0;
    // every register gets a known value, through the second port
    for (int a = 0; a < els_lp; a++) begin
      w_v = 2'b10; w_addr[1] = a; w_data[1] = random_word();
      model[a] = w_data[1];
      @(posedge clk); #1;
    end
    for (int a0 = 0; a0 < els_lp; a0++)
      for (int a1 = 0; a1 < els_lp; a1++)
        for (int v = 0; v < 4; v++) begin
          w_v = v[1:0];
          w_addr[0] = a0; w_addr[1] = a1;
          w_data[0] = random_word(); w_data[1] = random_word();
          r_v = '1;
          r_addr[0] = a0; r_addr[1] = a1; r_addr[2] = $urandom_range(els_lp - 1);
          // the model takes the second port first, so that the first wins on one register
          if (w_v[1]) model[a1] = w_data[1];
          if (w_v[0]) model[a0] = w_data[0];
          @(posedge clk); #1;
          for (int i = 0; i < rs_lp; i++) begin
            checks++;
            if (r_data[i] !== value_of(r_addr[i])) begin
              errors++;
              if (errors <= 10)
                $display("[REGFILE] x0_tied=%0d mismatch: w_v=%b a0=%0d a1=%0d, read port %0d of x%0d gives %h, expected %h",
                  x0_tied_to_zero_p, w_v, a0, a1, i, r_addr[i], r_data[i], value_of(r_addr[i]));
            end
          end
        end
    w_v = '0; r_v = '0;
    $display("[REGFILE] x0_tied=%0d: 4096 write combinations, %0d reads checked, %0d wrong",
      x0_tied_to_zero_p, checks, errors);
    done = 1'b1;
  end
endmodule

module regfile_tb;
  bit clk = 1'b0;
  always #5 clk = ~clk;
  logic done0, done1;
  int errors0, errors1, checks0, checks1;
  regfile_check #(.x0_tied_to_zero_p(0)) c0 (.clk(clk), .done(done0), .errors(errors0), .checks(checks0));
  regfile_check #(.x0_tied_to_zero_p(1)) c1 (.clk(clk), .done(done1), .errors(errors1), .checks(checks1));
  initial begin
    wait (done0 && done1);
    if (errors0 == 0 && errors1 == 0) $display("ALL REGFILE CHECKS PASS");
    else $display("REGFILE CHECKS FAILED");
    $finish;
  end
endmodule
