# Unit test of the icache's dual-issue marks, for lines of 2, 4, 8 and 16 words (icache_tb.sv).
#   make            build and run with Verilator
#   make SIM=vcs    with VCS

TB_DIR           := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
BSG_MANYCORE_DIR ?= $(abspath $(TB_DIR)/../..)
BASEJUMP_STL_DIR ?= $(abspath $(BSG_MANYCORE_DIR)/../basejump_stl)
BUILD            ?= $(TB_DIR)/build
VERILATOR        ?= verilator
VCS              ?= vcs
V   := $(BSG_MANYCORE_DIR)/v
SRC := +incdir+$(BASEJUMP_STL_DIR)/bsg_misc +incdir+$(V) +incdir+$(V)/vanilla_bean \
       +libext+.sv+.v -y $(BASEJUMP_STL_DIR)/bsg_mem -y $(BASEJUMP_STL_DIR)/bsg_misc \
       $(V)/bsg_manycore_pkg.sv $(V)/vanilla_bean/bsg_vanilla_pkg.sv \
       $(V)/vanilla_bean/dual_issue_pair.sv $(V)/vanilla_bean/icache.sv $(TB_DIR)/icache_tb.sv

.PHONY: test clean
test:
	mkdir -p $(BUILD)
ifeq ($(SIM),vcs)
	cd $(BUILD) && $(VCS) -full64 -sverilog -assert svaext -timescale=1ns/1ps -top icache_tb -o sim $(SRC) > build.log 2>&1
else
	$(VERILATOR) --binary --timing --assert -Wno-fatal -O2 --top-module icache_tb -Mdir $(BUILD) -o sim $(SRC) > $(BUILD)/build.log 2>&1
endif
	@$(BUILD)/sim > $(BUILD)/run.log 2>&1 \
	  && ! grep -Eq 'BSG_(FAIL|TIMEOUT|ERROR)|%Error|Assertion failed|(^|[^[:alnum:]_])(Error|ERROR|Fatal|FATAL)([^[:alnum:]_]|$$)|\[XFAIL\]' $(BUILD)/run.log \
	  && grep ICACHE $(BUILD)/run.log \
	  && grep -q "ALL ICACHE CHECKS PASS" $(BUILD)/run.log

clean:
	rm -rf $(BUILD)
