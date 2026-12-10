# Unit testbench for the vanilla core's icache. See README.md.
#
#   make test        build and run the configurations in CONFIGS, SEEDS seeds each
#   make sim-W-E-B   build one: W ways, E entries, B words per block
#   SEEDS=<n>        seeds per configuration (default 4); CYCLES=<n> fetches per run (default 200000)

TB_DIR           := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
BSG_MANYCORE_DIR ?= $(abspath $(TB_DIR)/../..)
BASEJUMP_STL_DIR ?= $(abspath $(BSG_MANYCORE_DIR)/../basejump_stl)
BUILD            ?= $(TB_DIR)/build
VERILATOR        ?= verilator
SEEDS            ?= 4
CYCLES           ?= 200000

V   := $(BSG_MANYCORE_DIR)/v
BSG := $(BASEJUMP_STL_DIR)

# ways-entries-block
CONFIGS ?= 1-64-4 1-1024-4 2-64-4 4-64-4 2-1024-4 4-1024-4 2-64-2 2-64-8 8-256-4

.PHONY: test clean
test: $(addprefix $(BUILD)/,$(addsuffix /sim,$(CONFIGS)))
	@st=0; for c in $(CONFIGS); do for s in $$(seq 1 $(SEEDS)); do \
	  out=$$($(BUILD)/$$c/sim +seed=$$s +cycles=$(CYCLES) 2>&1); \
	  if echo "$$out" | grep -q '^PASS'; then echo "$$out" | grep '^icache_tb'; \
	  else echo "$$out" | tail -5; echo "FAIL: $$c seed $$s"; st=1; fi; \
	done; done; exit $$st

$(BUILD)/%/sim: $(TB_DIR)/icache_tb.sv $(V)/vanilla_bean/icache.sv
	$(eval cfg := $(subst -, ,$*))
	mkdir -p $(BUILD)/$*
	$(VERILATOR) --binary --timing --assert -Wno-fatal -Wno-lint -Wno-style -O2 \
	  --top-module icache_tb -Mdir $(BUILD)/$* -o sim \
	  -Gicache_ways_p=$(word 1,$(cfg)) -Gicache_entries_p=$(word 2,$(cfg)) \
	  -Gicache_block_size_in_words_p=$(word 3,$(cfg)) \
	  +libext+.sv+.v -y $(BSG)/bsg_misc -y $(BSG)/bsg_mem -y $(V)/vanilla_bean \
	  +incdir+$(BSG)/bsg_misc +incdir+$(V) +incdir+$(V)/vanilla_bean \
	  $(BSG)/bsg_misc/bsg_defines.sv $(V)/bsg_manycore_pkg.sv $(V)/vanilla_bean/bsg_vanilla_pkg.sv \
	  $(TB_DIR)/icache_tb.sv > $(BUILD)/$*/build.log 2>&1 \
	  || { tail -20 $(BUILD)/$*/build.log; exit 1; }

clean:
	rm -rf $(BUILD)
