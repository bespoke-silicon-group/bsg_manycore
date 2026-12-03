# Horizontal tunnel router

`v/chip/bsg_manycore_hor_tunnel_router.sv` is an E/W edge router for pods that
are hardened as separate blocks with SDR links between them. It sits where
`bsg_manycore_hor_io_router` sits: one per row, at x = first pod column - 1 on
the west edge, or last pod column + 1 on the east edge.

Everything the router sends out of the pod goes onto one link per network, the
tunnel, which is meant to be carried by the P-port SDR. That covers P, the
outward local and ruche outputs, and the R-1 ruche lanes that pass over the
router. Everything that arrives on the tunnel enters the router's P input and
is routed from scratch by the stock decoder. X ruche therefore stops at pod
boundaries: an inter-pod crossing needs one SDR link per row per network
instead of one per lane.

The tunnel connects to the neighbour pod's edge router on an inner edge, or to
an accelerator on an outer edge. On an inner edge the two routers share
coordinates with the neighbour's boundary columns. That is harmless because
they never consume packets; their P output is the tunnel.

## Strap

`inner_edge_i` is static and tied at the top level. It only affects N/S.

- **0, outer edge.** N/S connect the edge column chain. Requests reach
  accelerators in other rows through the chain, and accelerator responses
  travel Y first along it.
- **1, inner edge.** The router's N/S outputs also go into the tunnel and the
  chain inputs are ignored. A request for the neighbour's boundary column in
  another row then crosses first and turns Y in the neighbour's real column. In
  a full pod that column can contain vcache tiles, whose E/W ports are stubbed,
  so the turn must not happen in the edge column.

## Notes

- Merge order: 0 P, 1 outward local, 2 outward ruche, 3 N, 4 S, then the
  pass-over lanes. Each network has its own `bsg_round_robin_n_to_1`.
- Each pass-over lane has a small input FIFO (`pass_fifo_els_p`). The FIFO
  stops the lane's ready from depending combinationally on the arbiter, which
  would otherwise create a round trip over the ruche wire.
- The landing lane carries both networks. `bsg_manycore_hor_io_router` ties off
  requests on that lane, which is only safe on an outer edge.
- Ports expect true polarity. The SDR wrapper must undo any ruche lane
  inversion at the pod boundary.

## Testbench

`test_bsg_manycore_hor_tunnel_router` builds two pods side by side. Each pod is
3 rows x 4 columns of stock dims-3 `bsg_manycore_mesh_node` with X ruche 2.
Four tunnel routers sit on the edges of every row:

- The inner pair is strapped inner, with the two tunnel ports wired directly
  to each other.
- The outer pair is strapped outer, with an accelerator endpoint on each
  tunnel.

Each of the 30 endpoints sends one request to every other endpoint and answers
every request it receives, using random injection and random backpressure. It
checks destination, source coordinates and payload tag on every packet. Monitors
flag anything sent off the end of a column. At the end, the testbench prints
per-router merge-input and chain transfer counts.

```
make run           # Verilator, SEEDS="1 2 3" by default
make break         # pass-over lanes disconnected; expected to fail
```

What the testbench does not cover: vcache rows, Y ruche, `bsg_link_sdr`, and
pod/SDR-wrapper integration.
