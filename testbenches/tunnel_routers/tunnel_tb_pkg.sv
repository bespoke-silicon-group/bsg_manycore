package tunnel_tb_pkg;
  // 2x2 pods + a DMA block below them, all routers stock dims-4 with X and Y
  // ruche 2. Every block has tunnel routers on all four sides.
  //
  //   pod (k, pc): k = pod row (0 top), pc = pod column (0 left)
  //     x = POD_X0 + POD_COLS*pc .. +POD_COLS-1
  //     y = POD_Y0 + POD_PITCH_Y*k .. +POD_ROWS-1
  //   DMA block: x = POD_X0 .. POD_X0 + 2*POD_COLS - 1, y = DMA_Y0, DMA_Y0+1
  //     (directly below the bottom pods, so the S tunnel routers of the bottom
  //     pods share row DMA_Y0 with the DMA tiles, and the DMA block's N tunnel
  //     routers share the bottom pods' last row)
  //   accelerators: x = ACC_X_W / ACC_X_E, on every pod row
  //
  // Between the pod rows there is a coordinate gap (POD_PITCH_Y > POD_ROWS + 2),
  // so that pair of N/S tunnel routers does not duplicate a real row.

  localparam int XW = 7, YW = 7, AW = 28, DW = 32;

  localparam int POD_ROWS    = 4;
  localparam int POD_COLS    = 4;
  localparam int POD_X0      = 8;
  localparam int POD_Y0      = 10;
  localparam int POD_PITCH_Y = 8;

  localparam int DMA_ROWS = 2;
  localparam int DMA_COLS = 2*POD_COLS;
  localparam int DMA_X0   = POD_X0;
  localparam int DMA_Y0   = POD_Y0 + POD_PITCH_Y + POD_ROWS;

  localparam int ACC_X_W = POD_X0 - 1;
  localparam int ACC_X_E = POD_X0 + 2*POD_COLS;

  localparam int POD_EP     = POD_ROWS*POD_COLS;
  localparam int NUM_POD_EP = 4*POD_EP;
  localparam int DMA_ID0    = NUM_POD_EP;
  localparam int ACC_ID0    = DMA_ID0 + DMA_ROWS*DMA_COLS;
  localparam int NUM_EP     = ACC_ID0 + 2*2*POD_ROWS;

  // endpoint ids:
  //   pod tiles:    (k*2 + pc)*POD_EP + r*POD_COLS + c
  //   DMA tiles:    DMA_ID0 + r*DMA_COLS + c
  //   accelerators: ACC_ID0 + side*2*POD_ROWS + k*POD_ROWS + r   (side 0 = west)
  function automatic int pod_id0(int k, int pc);
    return (k*2 + pc)*POD_EP;
  endfunction

  function automatic int ep_x(int id);
    if (id < DMA_ID0) return POD_X0 + POD_COLS*((id / POD_EP) % 2) + (id % POD_COLS);
    if (id < ACC_ID0) return DMA_X0 + (id - DMA_ID0) % DMA_COLS;
    return ((id - ACC_ID0) / (2*POD_ROWS)) ? ACC_X_E : ACC_X_W;
  endfunction

  function automatic int ep_y(int id);
    if (id < DMA_ID0) return POD_Y0 + POD_PITCH_Y*((id / POD_EP) / 2) + (id % POD_EP) / POD_COLS;
    if (id < ACC_ID0) return DMA_Y0 + (id - DMA_ID0) / DMA_COLS;
    return POD_Y0 + POD_PITCH_Y*(((id - ACC_ID0) % (2*POD_ROWS)) / POD_ROWS)
           + ((id - ACC_ID0) % POD_ROWS);
  endfunction
endpackage
