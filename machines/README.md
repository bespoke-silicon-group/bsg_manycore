```
Machine.machine.include parameters

- BSG_MACHINE_PODS_X                    =   x-dimension of the pod array.
- BSG_MACHINE_PODS_Y                    =   y-dimension of the pod array.

- BSG_MACHINE_GLOBAL_X                  =   x-dimension of manycore array.
- BSG_MACHINE_GLOBAL_Y                  =   y-dimension of manycore array (including the io router row).

- BSG_MACHINE_X_CORD_WIDTH              =   the global ({pod_x, subcord_x}) x coordinate width.
- BSG_MACHINE_Y_CORD_WIDTH              =   the global ({pod_y, subcord_y}) y coordinate width.
  It must equal BSG_MACHINE_X_CORD_WIDTH: a link leaves out the x or the y coordinate of a
  request, and all links have the same width (v/bsg_manycore_defines.svh).

- BSG_MACHINE_RUCHE_FACTOR_X            =   the [ruche](https://michaeltaylor.org/papers/Jung_NOCS_2020_Ruche_Networks.pdf) factor of the network.
                                            0 (e_network_mesh) or at least 2.
- BSG_MACHINE_RUCHE_FACTOR_Y            =   the Y ruche factor (default 0). 0, or at least 2 with RUCHE_FACTOR_X > 0
                                            (e_network_full_ruche_xy). The Y ruche links run through the vcache rows,
                                            connect the pod rows, and reach the host I/O row below the array. With more
                                            than one pod row, GLOBAL_Y must be a power of two and GLOBAL_Y - 2*NUM_VCACHE_ROWS
                                            must be 0, or a multiple of this factor with this factor <= NUM_VCACHE_ROWS
                                            (for example, factor 2 with 2 vcache rows); see v/bsg_manycore_pod_array.sv.
- BSG_MACHINE_BARRIER_RUCHE_FACTOR_X    =   the ruche factor of barrier network, 0 or more.
                                            The barrier has five directions (P/W/E/N/S) with both barrier ruche factors 0,
                                            seven (plus RW/RE) with this factor > 0, and nine (plus RN/RS) with
                                            BARRIER_RUCHE_FACTOR_Y > 0.
- BSG_MACHINE_BARRIER_RUCHE_FACTOR_Y    =   the Y ruche factor of the barrier network (default 0): 0 without Y ruche,
                                            otherwise at least 2, with BARRIER_RUCHE_FACTOR_X > 0. The vertical barrier
                                            links connect the pod rows when it is nonzero.

- BSG_MACHINE_NUM_VCACHE_ROWS           =   number of vcache rows on each side of pod (north and south).
- BSG_MACHINE_VCACHE_SET                =   number of sets in each vcache
- BSG_MACHINE_VCACHE_WAY                =   number of ways in each vcache
- BSG_MACHINE_VCACHE_BLOCK_SIZE_WORDS   =   number of words in each vcache block.
- BSG_MACHINE_VCACHE_DMA_DATA_WIDTH     =   vcache dma interface data width.
                                            (constraint: 32 <= DMA_DATA_WIDTH <= BLOCK_SIZE*32)
- BSG_MACHINE_NUM_VCACHES_PER_CHANNEL   =   number of vcaches allocated per one HBM2 channel (only for e_vcache_hbm2)
                                            (constraint for single pod: NUM_VCACHES_PER_CHANNEL <= 2*NUM_VCACHE_ROWS*BSG_MACHINE_GLOBAL_X)
- BSG_MACHINE_VCACHE_WORD_TRACKING      =   Enable word tracking in vcache.

- BSG_MACHINE_DMEM_ENTRIES              =   number of words in each tile's data memory.
- BSG_MACHINE_ICACHE_ENTRIES            =   number of words in each tile's icache, across all ways.
- BSG_MACHINE_ICACHE_TAG_WIDTH          =   icache tag width. The PC is ICACHE_TAG_WIDTH + log2(ICACHE_ENTRIES) bits
                                            (constraint: 22 bits, which the linker's 16MB text space assumes).
- BSG_MACHINE_ICACHE_BLOCK_SIZE_WORDS   =   number of words in each icache block.
- BSG_MACHINE_ICACHE_WAYS               =   icache associativity, a power of 2 (1 = direct mapped).
                                            Replacement is true LRU: with more than one way, each icache
                                            RAM row also holds WAYS*(WAYS-1)/2 bits of LRU order.
                                            (constraint: ICACHE_ENTRIES / BLOCK_SIZE_WORDS / WAYS >= 2)

- BSG_MACHINE_VCACHE_MISS_FIFO_ELS      =   number of entries in miss fifo (non-blocking vcache only).
- BSG_MACHINE_DRAM_SIZE_WORDS           =   the total size of main memory. 2GB max, but it can be set to lower.
- BSG_MACHINE_DRAM_BANK_SIZE_WORDS      =   the size of address space spanned by each bank.
                                            This is usually BSG_MACHINE_DRAM_SIZE_WORDS divided by BSG_MACHINE_GLOBAL_X.
- BSG_MACHINE_DRAM_INCLUDED             =   This flag indicates whether the main memory is available.
                                            If this flag is set to zero, the manycore can only operate in NO-DRAM mode,
                                            meaning that the vcache is only used as block memory.

- BSG_MACHINE_MAX_EPA_WIDTH             =   Width of word address on the mesh network.
- BSG_MACHINE_BRANCH_TRACE_EN           =   Enable branch trace.
- BSG_MACHINE_HETERO_TYPE_VEC           =   Hetero type vector. Default configuration is 'default:0'.

- BSG_MACHINE_ORIGIN_Y_CORD             =   The y-coordinate of the NW-most tile in the manycore pod array
- BSG_MACHINE_ORIGIN_X_CORD             =   The x-coordinate of the NW-most tile in the manycore pod array

- BSG_MACHINE_HOST_Y_CORD               =   The y-coordinate of the manycore host device (x86, BlackParrot)
- BSG_MACHINE_HOST_X_CORD               =   The x-coordinate of the manycore host device (x86, BlackParrot)

- BSG_MACHINE_MEM_CFG                   =   e_vcache_non_blocking_axi4_nonsynth_mem
- BSG_MACHINE_DRAMSIM3_PKG              =   Specify the dramsim3 setting. (only applicable if BSG_MACHINE_MEM_CFG is hbm2)
                                            Use this to instantiate custom accelerator instead of vanilla core.

- BSG_MACHINE_SUBARRAY_X                =   A physical design parameter breaking up pods into smaller hierarchical columns
- BSG_MACHINE_SUBARRAY_Y                =   A physical design parameter breaking up pods into smaller hierarchical rows

- BSG_MACHINE_IPOLY_HASHING             =   Enable IPOLY DRAM hashing;
```

A machine directory can also have `verilator_threads.vlt`, a Verilator
configuration file for its multithreaded simulator, `simsc-t<n>`
(`VERILATOR_SIM_THREADS=n`, see Makefile.verilator). pod\_1x1's places the
tiles and vcaches on 2, 4, 8 or 16 threads with `threads_group`.
