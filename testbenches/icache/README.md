# icache unit testbench

`icache_tb.sv` drives the vanilla core's icache (`v/vanilla_bean/icache.sv`) on its own,
the way the core does: it fetches sequential words within a block, which do not read the
RAM, and jumps to random blocks, back to back. It does not read the RAM while
`lru_stall_o` is set or write it while `lru_busy_o` is set. On a miss it refills the block
and fetches the PC again.

The blocks come from a pool three times the size of the cache, so the sets keep
conflicting. A model of true LRU over the blocks of each set predicts every hit and miss,
and every instruction is checked. The icache's own simulation checks run too: with more
than one way, every refill must take the way used longest ago, and the queue of LRU
order writes must not overflow.

    make test                 # each configuration in CONFIGS, 4 seeds of 200000 fetches
    make test SEEDS=10 CYCLES=1000000
    make test CONFIGS="2-1024-4 4-1024-4"   # ways-entries-block

It needs Verilator 5. `BASEJUMP_STL_DIR` defaults to `../basejump_stl` next to this
repository. Each run prints its counts, among them the LRU order writes, the cycles the
fetch stalled on a full queue of them, and the reads that took a queued order.
