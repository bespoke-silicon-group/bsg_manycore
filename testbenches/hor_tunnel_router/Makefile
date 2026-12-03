BSG_MANYCORE_DIR := $(abspath ../..)
BASEJUMP_STL_DIR ?= $(abspath $(BSG_MANYCORE_DIR)/../basejump_stl)

VERILATOR ?= verilator
BUILD_DIR ?= $(CURDIR)/build
SEEDS     ?= 1 2 3
TOP       := test_bsg_manycore_hor_tunnel_router

VFLAGS := --binary --timing -j 0 -Wno-fatal -Wno-lint -Wno-style -Wno-UNOPTFLAT -Wno-MULTIDRIVEN

VINCS := +incdir+$(BASEJUMP_STL_DIR)/bsg_misc \
         +incdir+$(BASEJUMP_STL_DIR)/bsg_noc \
         +incdir+$(BSG_MANYCORE_DIR)/v

VLIBS := -y $(BASEJUMP_STL_DIR)/bsg_misc \
         -y $(BASEJUMP_STL_DIR)/bsg_dataflow \
         -y $(BASEJUMP_STL_DIR)/bsg_noc \
         -y $(BASEJUMP_STL_DIR)/bsg_mem \
         -y $(BSG_MANYCORE_DIR)/v

VSRCS := $(BASEJUMP_STL_DIR)/bsg_misc/bsg_defines.sv \
         $(BASEJUMP_STL_DIR)/bsg_noc/bsg_noc_pkg.sv \
         $(BASEJUMP_STL_DIR)/bsg_noc/bsg_mesh_router_pkg.sv \
         $(BSG_MANYCORE_DIR)/v/bsg_manycore_pkg.sv \
         $(BSG_MANYCORE_DIR)/v/chip/bsg_manycore_hor_tunnel_router.sv \
         hor_tunnel_tb_pkg.sv \
         hor_tunnel_tb_ep.sv \
         $(TOP).sv

.PHONY: run break clean

# all-to-all traffic, one run per seed
run: $(BUILD_DIR)/obj/sim
	for s in $(SEEDS); do $< +verilator+seed+$$s || exit 1; done

# sanity check of the testbench: disconnect the pass-over lanes, expect failure
break: $(BUILD_DIR)/obj_break/sim
	! $< +verilator+seed+1

$(BUILD_DIR)/obj/sim: $(VSRCS)
	mkdir -p $(BUILD_DIR)
	$(VERILATOR) $(VFLAGS) $(VINCS) $(VLIBS) $(VSRCS) --top-module $(TOP) --Mdir $(BUILD_DIR)/obj -o sim

$(BUILD_DIR)/obj_break/sim: $(VSRCS)
	mkdir -p $(BUILD_DIR)
	$(VERILATOR) $(VFLAGS) $(VINCS) $(VLIBS) $(VSRCS) --top-module $(TOP) --Mdir $(BUILD_DIR)/obj_break -o sim \
		+define+BREAK_PASS

clean:
	rm -rf $(BUILD_DIR)
