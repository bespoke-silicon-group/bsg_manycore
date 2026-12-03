BSG_MANYCORE_DIR := $(abspath ../..)
BASEJUMP_STL_DIR ?= $(abspath $(BSG_MANYCORE_DIR)/../basejump_stl)

VERILATOR ?= verilator
BUILD_DIR ?= $(CURDIR)/build
SEEDS     ?= 1 2 3
TOP       := test_bsg_manycore_tunnel_routers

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
         $(BSG_MANYCORE_DIR)/v/chip/bsg_manycore_ver_tunnel_router.sv \
         tunnel_tb_pkg.sv \
         tunnel_tb_ep.sv \
         tunnel_tb_block.sv \
         $(TOP).sv

.PHONY: run break model clean

# all-to-all traffic, one run per seed
run: $(BUILD_DIR)/obj/sim
	for s in $(SEEDS); do $< +verilator+seed+$$s || exit 1; done

# sanity checks of the testbench: disconnect the X or the Y pass-over lanes,
# each must fail
break: $(BUILD_DIR)/obj_xpass/sim $(BUILD_DIR)/obj_ypass/sim
	! $(BUILD_DIR)/obj_xpass/sim +verilator+seed+1
	! $(BUILD_DIR)/obj_ypass/sim +verilator+seed+1

# Python path model of both routers at full size (no simulator, about 2 min)
model:
	cd model && python3 -B tunnel.py && python3 -B tunnel_y.py

# g++ temporaries go in the build dir (/tmp may be a small tmpfs)
define build
	mkdir -p $(BUILD_DIR)
	TMPDIR=$(BUILD_DIR) $(VERILATOR) $(VFLAGS) $(VINCS) $(VLIBS) $(VSRCS) --top-module $(TOP) \
		--Mdir $(BUILD_DIR)/$(1) -o sim $(2)
endef

$(BUILD_DIR)/obj/sim: $(VSRCS)
	$(call build,obj,)

$(BUILD_DIR)/obj_xpass/sim: $(VSRCS)
	$(call build,obj_xpass,+define+BREAK_XPASS)

$(BUILD_DIR)/obj_ypass/sim: $(VSRCS)
	$(call build,obj_ypass,+define+BREAK_YPASS)

clean:
	rm -rf $(BUILD_DIR)
