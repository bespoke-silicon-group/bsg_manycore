package hor_tunnel_tb_pkg;
  // Two pods side by side (TL, TR), ROWS rows, COLS interior columns each.
  //   TL interior x = 4 .. 4+COLS-1, TR interior x = 4+COLS .. 4+2*COLS-1
  //   edge routers: TL-west x=3 (outer), TL-east x=4+COLS (inner),
  //                 TR-west x=3+COLS (inner), TR-east x=4+2*COLS (outer)
  //   rows y = 1 .. ROWS
  localparam int ROWS    = 3;
  localparam int COLS    = 4;
  localparam int NUM_INT = 2*COLS*ROWS;
  localparam int NUM_EP  = NUM_INT + 2*ROWS;   // + accelerators on both outer edges

  // endpoint ids: interior r*2*COLS + g (g = global interior column),
  //               accelerators NUM_INT + side*ROWS + r (side 0 = west, 1 = east)
  function automatic int ep_x(int id);
    if (id < NUM_INT) return 4 + (id % (2*COLS));
    return ((id - NUM_INT) / ROWS) ? (4 + 2*COLS) : 3;
  endfunction

  function automatic int ep_y(int id);
    if (id < NUM_INT) return 1 + id / (2*COLS);
    return 1 + (id - NUM_INT) % ROWS;
  endfunction
endpackage
