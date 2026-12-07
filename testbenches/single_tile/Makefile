# Single-tile testbench: one bsg_manycore_tile_compute_mesh, random and directed programs,
# varied timing. See README.md.
#
#   make                  build this tree's simulators: dual issue off (build/new/sim), with an integer
#                         instruction (build/on1/sim), also with an FLW (build/on2/sim), also with
#                         an FSW (build/on3/sim) and also with pointer bumps (build/on4/sim)
#   make test             random, cases and xinit (no xinit with SIM=vcs)
#   make random [N=300]   N random programs in each of five modes, under 5 to 17 timing conditions each
#   make cases            427 directed cases
#   make xinit            the same output from zeros and from random initial values (Verilator only)
#   make mutants          do the checks catch 111 bugs put into the dual-issue logic? (Verilator only)
#   REF=<git revision>    also build that revision's RTL: it must print what this tree prints
#   SIM=vcs               build with VCS instead of Verilator (four-state, with xcheck.sv)
#   JOBS=<n>              simulations run at once (default 8)

TB_DIR           := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
BSG_MANYCORE_DIR ?= $(abspath $(TB_DIR)/../..)
BASEJUMP_STL_DIR ?= $(abspath $(BSG_MANYCORE_DIR)/../basejump_stl)
HARDFLOAT_DIR    ?= $(BSG_MANYCORE_DIR)/imports/HardFloat
BUILD            ?= $(TB_DIR)/build
N                ?= 300
export BASEJUMP_STL_DIR HARDFLOAT_DIR BUILD

SIMS := --sim $(BUILD)/new/sim --on $(BUILD)/on1/sim --on $(BUILD)/on2/sim --on $(BUILD)/on3/sim --on $(BUILD)/on4/sim $(if $(REF),--ref $(BUILD)/ref/sim)
SRCS := $(addprefix $(TB_DIR)/,tile_tb.sv xcheck.sv dual_cov.sv files.f.in build.sh) \
        $(wildcard $(BSG_MANYCORE_DIR)/v/*.sv* $(BSG_MANYCORE_DIR)/v/vanilla_bean/*.sv*)

.PHONY: all sim ref test random cases xinit mutants clean
all: sim
sim: $(BUILD)/new/sim $(BUILD)/on1/sim $(BUILD)/on2/sim $(BUILD)/on3/sim $(BUILD)/on4/sim $(if $(REF),ref)
test: random cases $(if $(filter vcs,$(SIM)),,xinit)

$(BUILD)/new/sim: $(SRCS)
	$(TB_DIR)/build.sh $(BUILD)/new $(BSG_MANYCORE_DIR)/v

# the same RTL with dual issue on, at each level
$(BUILD)/on%/sim: $(SRCS)
	$(TB_DIR)/build.sh $(BUILD)/on$* $(BSG_MANYCORE_DIR)/v +define+BSG_VANILLA_DUAL_ISSUE=$*

# the RTL of another revision under this testbench
ref:
	rm -rf $(BUILD)/ref && mkdir -p $(BUILD)/ref
	git -C $(BSG_MANYCORE_DIR) archive $(REF) v | tar -x -C $(BUILD)/ref
	$(TB_DIR)/build.sh $(BUILD)/ref $(BUILD)/ref/v

random: sim
	st=0; for m in plain irq nest far int; do python3 $(TB_DIR)/run.py $$m 1 $(N) $(SIMS) || st=1; done; exit $$st

cases: sim
	python3 $(TB_DIR)/cases.py $(SIMS)

xinit: sim
	python3 $(TB_DIR)/xinit.py 301 4 $(SIMS)

mutants: $(BUILD)/new/sim
	python3 $(TB_DIR)/mutants.py

clean:
	rm -rf $(BUILD)
