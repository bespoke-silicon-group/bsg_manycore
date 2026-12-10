# Ruche Y compute tiles, arrays and pods

With `ruche_factor_Y_p >= 2`, `bsg_manycore_tile_compute` adds ruche Y to the
ruche X of `ruche_factor_X_p`. Its vertical links are `[ruche_factor_Y_p:0]` on
each side, laid out like the horizontal ones: `[0]` connects to the router's
N/S ports, `[1]` to RN/RS, and `[2..R]` feed through to the other side. The
vertical barrier links are `[barrier_ruche_factor_Y_p:0]` in the same way.

The Y ruche links are column links, like N/S: requests leave out destination
X, which the receiving router fills in from its own X; responses keep every
field, because YX response routing still needs destination X. The W, E and
ruche X links are row links (`bsg_manycore_row_link_sif_s`), which leave out
source Y of requests and Y of responses. The proc link from the endpoint is a
row link for requests and the one to it a column link (see
[`bsg_manycore_defines.svh`](../../v/bsg_manycore_defines.svh)).
Vanilla P ports keep credit flow control and three-entry input FIFOs.

The barrier has five directions (P/W/E/N/S, root selector 5) with both barrier
ruche factors 0, seven (plus RW/RE, root selector 7) with
`barrier_ruche_factor_X_p > 0`, and nine (plus RN/RS, root selector 9) with
`barrier_ruche_factor_Y_p > 0`. Ruche Y needs `ruche_factor_X_p > 0`,
`barrier_ruche_factor_X_p > 0` and `barrier_ruche_factor_Y_p >= 2`; without it,
`barrier_ruche_factor_Y_p` is 0. `bsg_hw_barrier_config_init` generates the
matching tree when built with `BARRIER_RUCHE_FACTOR_X` and
`BARRIER_RUCHE_FACTOR_Y` set to the machine's barrier factors.

`bsg_manycore_tile_compute_array` keeps its `y[r].x[c].tile` instance paths.
North boundary stages connect directly; stages between rows and on the south
boundary rotate through `bsg_ruche_buffer`, as on the X axis.

`bsg_manycore_pod` connects the Y links of the compute subarrays and the
north and south vcache rows, and exports them, with the vertical barrier
links of its top and bottom compute rows. `bsg_manycore_pod_array` connects
pod rows (the barrier links when `barrier_ruche_factor_Y_p > 0`) and ties off
the barrier links at its north and south edges, since vcaches do not take part
in barriers. The testbench terminates the data links above the array and below
the host I/O row with `bsg_manycore_ruche_y_link_sif_tieoff`, which gives
stage- and polarity-aware idle values and reports packets that reach it.
The host I/O row uses `bsg_manycore_io_router_ruche_y`.
Machines set the factors with `BSG_MACHINE_RUCHE_FACTOR_Y` and
`BSG_MACHINE_BARRIER_RUCHE_FACTOR_Y` (default 0) and select
`e_network_full_ruche_xy` when they are nonzero.

### Routing

Requests are routed XY and responses YX. Once a request turns into Y it takes
local hops until the remaining distance is a multiple of the ruche factor, then
rides a ruche link to its destination row. A response rides ruche links while
it is more than the factor away and finishes with local hops.

Ruche Y requires a power-of-two `num_tiles_y_p`, so the south vcache rows
directly follow the compute rows in Y. Pod rows sit two `pod_y` coordinates
apart, so global Y skips `G = num_tiles_y_p - 2*num_vcache_rows_p` values
between one pod row's south vcache rows and the next pod row's north vcache
rows. The ruche links join the physically adjacent rows, but the router counts
the gap as `G` extra rows. With more than one pod row this routes correctly
only when `G == 0`, or when `G` is a multiple of `ruche_factor_Y_p` and
`ruche_factor_Y_p <= num_vcache_rows_p`:

- A `G` that is not a multiple of the factor shifts requests onto a ruche link
  that misses their destination.
- A factor larger than `num_vcache_rows_p` lets a response overshoot the first
  compute row past the gap. Vcaches never receive responses, so the vcache
  rows absorb the error otherwise.

`G` is even, so a factor of 2 works whenever `num_vcache_rows_p >= 2`.
`bsg_manycore_pod_array` checks this at simulation start. The comment in
`bsg_manycore_mesh_node` describes how to lift the restriction without
changing the BaseJump STL router, by translating Y coordinates to physical
rows where packets enter and leave the network.

## Regression

Run with Xcelium, or with Verilator (`SIM=verilator`), and the sibling
BaseJump STL checkout:

```sh
make -C testbenches/compute_ruche run RUCHE_FACTOR_Y=3
make -C testbenches/compute_ruche run \
  TOP=test_bsg_manycore_tile_compute_array_ruche RUCHE_FACTOR_Y=3
```

Repeat with factors 2 and 0, and optionally an independent barrier factor:

```sh
make -C testbenches/compute_ruche run \
  TOP=test_bsg_manycore_tile_compute_array_ruche \
  RUCHE_FACTOR_Y=2 BARRIER_RUCHE_FACTOR_Y=3
```

Use `BUILD_DIR` to put simulator outputs outside the source tree. Tile tests
isolate both sides of the processor endpoint and control barrier configuration.
They check both Y directions, compression, stalls/draining, passive X/Y stages,
X routing, and three-packet P credit return on both networks. Array tests check
every Y wire/stage/polarity, actual Y ruche hops on XY requests and YX responses
across two columns, and a delayed-arrival barrier in both sense phases.

Pod routing tests isolate the processor/cache endpoints, send requests from
both ends of a 2x4 compute array to the opposite vcache row, and send responses
back to a different X coordinate. They verify real Y ruche hops, stalls and
draining, and a delayed-arrival barrier across subarrays. The test drives the
pod's Y ruche edge inputs with idle values, since the pod array and the
testbench terminate them in a machine:

```sh
make -C testbenches/compute_ruche run \
  TOP=test_bsg_manycore_pod_ruche RUCHE_FACTOR_Y=3
make -C testbenches/compute_ruche run \
  TOP=test_bsg_manycore_pod_ruche \
  RUCHE_FACTOR_Y=2 BARRIER_RUCHE_FACTOR_Y=3 SUBARRAY_X=1 SUBARRAY_Y=4
```

`SUBARRAY_X/Y` select the pod test's hierarchy split (defaults 2x2); 1x1,
2x2 and 1x4 cover single-subarray, multi-column, and single-row subarrays.
Factors 0, 2 and 3 cover the configuration without ruche Y and both ruche
parities.

For a full-system SPMD test of both Y barrier directions, see
[`hw_barrier_y_ruche_test`](../../software/spmd/hw_barrier_y_ruche_test/README.md).
