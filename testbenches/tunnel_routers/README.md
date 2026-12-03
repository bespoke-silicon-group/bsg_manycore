# Tunnel routers

Two edge routers for pods that are hardened as separate blocks with SDR links
between them. Both reduce a block boundary to one link per network per row
(E/W) or per column (N/S). Ruche stops at block boundaries in both directions:
anything that arrives through a tunnel enters the router's P input and the
stock decoder routes it from scratch. Neither router needs coordinate
translation.

| | `bsg_manycore_hor_tunnel_router` | `bsg_manycore_ver_tunnel_router` |
|---|---|---|
| position | x = first column - 1 (W), last column + 1 (E), one per row | y = first row - 1 (N), last row + 1 (S), one per column |
| router | stock dims-3 `bsg_manycore_mesh_node` | stock dims-4 `bsg_manycore_mesh_node`, RE/RW unused |
| merged onto the tunnel | P, outward local, outward ruche, N, S (inner edge), R-1 pass-over lanes | P, outward local, outward ruche, W, E, R-1 pass-over lanes |
| strap | `inner_edge_i` | none |
| ruche link types | `ruche_x` (src_y / dest_y trimmed) | `ruche_y` (fwd dest_x trimmed) |

Each pass-over lane has a small input FIFO (`pass_fifo_els_p`). The FIFO stops
the lane's ready from depending combinationally on the merge arbiter, which
would otherwise create a round trip over the ruche wire. Ports expect true lane
polarity.

## Horizontal: `inner_edge_i`

The strap is static and tied at the top level. It only affects N/S.

- **0, outer edge.** The tunnel goes to an accelerator. N/S chain the edge
  column: requests reach accelerators in other rows through the chain, and
  accelerator responses travel Y first along it. Where pods are stacked, the
  outer edge columns continue across the block boundary on a corner link.
- **1, inner edge.** The tunnel goes to the neighbour pod's edge router. That
  router shares coordinates with the neighbour's boundary column, so a request
  for that column in another row would turn Y in the edge column. With the strap
  the router's N/S outputs go into the tunnel too and the chain is ignored. The
  request crosses first and turns Y in the neighbour's real column. In a full
  pod that column can hold vcache tiles, whose E/W ports are stubbed.

## Vertical: no strap, no chain

A request reaches a vertical tunnel router only after its X routing is done, so
it never turns there. A response turns there only when its destination row is
the router's row, which on a back-to-back pair is the neighbour block's
boundary row. The router's W/E outputs therefore always go into the tunnel, and
the response turns in the neighbour's real row.

An E/W chain along the edge row would not work in any case: once a response
moves along a row, the stock dims-4 decoder asks for X ruche, and the edge row
has none. A block attached to a vertical tunnel must therefore route between its
own columns, the way a pod or the DMA block below does. A bare endpoint per
column would receive responses meant for its neighbours.

## Testbench

`test_bsg_manycore_tunnel_routers` builds 2x2 pods and a DMA block. Every
block is a `tunnel_tb_block`: stock dims-4 routers with X and Y ruche 2, an
endpoint on each, and tunnel routers on all four sides. Blocks connect only
through tunnels and corner links.

- pods: 4 x 4, with a coordinate gap between the two pod rows, so that pair of
  vertical routers does not duplicate a real row.
- DMA block: 2 rows x 8 columns directly below the bottom pods, with vertical
  routers on its north side only. The bottom pods' south routers share the
  first DMA row, and the DMA block's north routers share the pods' last row,
  so both directions of the turn-in-the-neighbour path are exercised.
- accelerators: on the outer E/W tunnels of every pod row. The DMA block's hor
  tunnels are tied off; its edge routers only extend the outer edge-column
  chains.
- top N tunnels: tied off. Monitors flag anything sent to a tied-off tunnel or
  chain end.

Each of the 96 endpoints sends one request to every other endpoint and answers
every request, with random injection and random backpressure. It checks
destination, source coordinates and payload tag on every packet. At the end the
testbench prints per-edge merge-input counts, chain counts and corner-link
counts.

```
make run           # Verilator, SEEDS="1 2 3" by default
make break         # X pass-over lanes cut, then Y pass-over lanes cut; each must fail
```

## Routing model

`model/` holds the Python path model the routers were designed with. It builds
the full-size system: 2x2 pods of 16 x 8 compute tiles with vcache rows (E/W
stubbed), X and Y ruche 2, a two-row DMA block, and accelerators on the outer
E/W edges. It walks every source/destination pair in both networks through
the stock decoder and connection matrices and checks that the channel
dependency graph is acyclic. It covers routing and deadlock freedom, not flow
control; the testbench covers that. Some variants are the rejected
alternatives, so the output shows why each rule is needed.

- `tunnel.py`: E/W tunnels, Y transparent. `a_stock` and `a_unstub` fail
  (why the strap exists); `b_mode` and `b_novc` pass.
- `tunnel_y.py`: tunnels on all four sides. `y_funnel` passes; `y_noEW` fails
  (why the vertical router's W/E go into the tunnel); `y_gap13` passes (pod-row
  spacing is unconstrained).

```
make model         # about 2 minutes, prints per-variant failure counts
```

Not covered: vcache tiles (stubbed E/W; the model covers them), `bsg_link_sdr`, ruche lane polarity at
the boundary, the barrier network, and integration with `bsg_manycore_pod_ruche`
and the SDR wrappers.
