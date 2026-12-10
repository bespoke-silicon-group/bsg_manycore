# Y ruche vcache tile

With `ruche_factor_Y_p >= 2`, `bsg_manycore_tile_vcache` takes part in ruche Y.
Its vertical links are `[ruche_factor_Y_p:0]` on each side: `[0]` connects to
the router's N/S ports, `[1]` to RN/RS, and `[2..R]` feed through to the other
side. The router then has four dimensions with E/W and RE/RW stubbed. With
factor 0 the vertical links are `[0:0]` and the router is the two-dimensional
mesh router.

The Y ruche links are column links, like N/S: requests leave out destination
X, which the receiving router fills in from its own X; responses keep every
field, because YX response routing still needs destination X. See
[`bsg_manycore_defines.svh`](../../v/bsg_manycore_defines.svh).

`bsg_manycore_tile_vcache_array` rotates and buffers the stages between rows
and on its south side. The pod connects them to the compute subarrays and
exports them; the pod array connects pod rows, and the testbench terminates
them above the array and below the host I/O row. See
[routing](../compute_ruche/README.md#routing).

Run the focused test with Xcelium, or with Verilator (`SIM=verilator`):

```sh
make -C testbenches/vcache_ruche run RUCHE_FACTOR_Y=2
make -C testbenches/vcache_ruche run RUCHE_FACTOR_Y=3 SIM=verilator
```

`XRUN`, `VERILATOR`, `BASEJUMP_STL_DIR`, and `BUILD_DIR` can be overridden.
The test isolates the cache-side router interface and checks N/S delivery,
local-to-ruche and ruche-to-ruche forwarding, response routing to a different
X coordinate, backpressure, and feedthrough for both ruche networks.
