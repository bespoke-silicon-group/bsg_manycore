# Unit test of the register file with two write ports (regfile_tb.sv), as dual issue level 2
# builds the FP register file: every combination of the two write enables and addresses, with x0
# tied to zero and not. The first port wins when both write one register.
#   make            build and run with Verilator
#   make SIM=vcs    with VCS

TB_DIR           := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
BSG_MANYCORE_DIR ?= $(abspath $(TB_DIR)/../..)
BASEJUMP_STL_DIR ?= $(abspath $(BSG_MANYCORE_DIR)/../basejump_stl)
BUILD            ?= $(TB_DIR)/build
VERILATOR        ?= verilator
VCS              ?= vcs
JOBS             ?= 8

V   := $(BSG_MANYCORE_DIR)/v
SRC := +incdir+$(BASEJUMP_STL_DIR)/bsg_misc +incdir+$(V)/vanilla_bean \
       +libext+.sv+.v -y $(V)/vanilla_bean -y $(BASEJUMP_STL_DIR)/bsg_mem -y $(BASEJUMP_STL_DIR)/bsg_misc \
       $(TB_DIR)/regfile_tb.sv

.PHONY: test clean

test:
	mkdir -p $(BUILD)
ifeq ($(SIM),vcs)
	cd $(BUILD) && $(VCS) -full64 -sverilog -assert svaext -timescale=1ns/1ps -top regfile_tb -o sim $(SRC) > build.log 2>&1
else
	$(VERILATOR) --binary --timing --assert -Wno-fatal -O2 -j $(JOBS) --top-module regfile_tb -Mdir $(BUILD) -o sim $(SRC) > $(BUILD)/build.log 2>&1
endif
	@$(BUILD)/sim > $(BUILD)/run.log 2>&1 \
	  && ! grep -Eq 'BSG_(FAIL|TIMEOUT|ERROR)|%Error|Assertion failed|(^|[^[:alnum:]_])(Error|ERROR|Fatal|FATAL)([^[:alnum:]_]|$$)|\[XFAIL\]' $(BUILD)/run.log \
	  && grep REGFILE $(BUILD)/run.log \
	  && grep -q "ALL REGFILE CHECKS PASS" $(BUILD)/run.log

clean:
	rm -rf $(BUILD)
