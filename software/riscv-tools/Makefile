# ##################################################################
# For CENTOS 7.XX
# ##################################################################
# 1. Make sure you have internet connections because we need to download the automake/autoconf
# 2. Make sure you have wget installed.
#
# #################################################################
# For CENTOS 6.XX
# #################################################################
# MBT 12-18-15
#
# 1. Ran these commands to get gcc-4.8  (on bb-91/bb-92) CENTOS 6.7
#
# wget http://people.centos.org/tru/devtools-2/devtools-2.repo -O /etc/yum.repos.d/devtools-2.repo
# yum install devtoolset-2-gcc devtoolset-2-binutils
# yum install devtoolset-2-gcc-c++ devtoolset-2-gcc-gfortran
#
# /opt/rh/devtoolset-2/root/usr/bin/gcc --version
#
# did not run: scl enable devtoolset-2 bash
#              source /opt/rh/devtoolset-2/enable

# 2. yum packages
# yum install libmpc
# assumed already installed: autoconf automake libtool curl gmp gawk bison flex texinfo gperf gcc48 gsed
#
#
.DEFAULT_GOAL := help

.PHONY: checkout-riscv-gnu-tools install-gcc

TARGET_ARCH       := rv32imaf
TARGET_ABI        := ilp32f
# -DSMALL_MEMORY shrinks newlib's malloc page size (as the old newlib fork's
# configure.host did); nothing else in the target libraries uses it.
TARGET_CFLAGS     := '-fno-common -DSMALL_MEMORY'
# Newlib's small struct _reent, as the fork had (newlib-nano always has it).
NEWLIB_FLAGS      := --enable-newlib-reent-small

LLVM_REPO         := llvm-project
LLVM_URL          := https://github.com/bespoke-silicon-group/$(LLVM_REPO)
LLVM_VERSION      := hb-dev # 2c0472120c0c1a3b0b613099e9bc579cf02f6c1c

TOOLCHAIN_REPO    := riscv-gnu-toolchain
TOOLCHAIN_URL     := https://github.com/riscv-collab/$(TOOLCHAIN_REPO)
# Upstream release; its submodules pin GCC 16.1.0, binutils 2.47 and newlib
# 4.6.0. Only those three are checked out.
TOOLCHAIN_VERSION := 2026.12.08
TOOLCHAIN_MODULES := gcc binutils newlib
# The bsg changes to GCC: -mtune=bsg_vanilla_2020 (the vanilla core's pipeline
# model), the __remote address space (bsg_attr_remote) and the single-precision
# soft-float routines in the ilp32f libgcc.
GCC_PATCH         := $(abspath gcc-bsg-manycore.patch)
# The isa spec before Zicsr and Zifencei were split out of I, so
# -march=rv32imaf still allows CSR instructions and fence.i.
TARGET_ISA_SPEC   := 2.2

DEPENDS_DIR       := depends

LIBGLOSS_DRAMFS_REPO    := libgloss-dramfs
LIBGLOSS_DRAMFS_URL     ?= https://github.com/black-parrot-sdk/$(LIBGLOSS_DRAMFS_REPO).git
# littlefs v2 from upstream, with mkdir()/rmdir() (black-parrot-sdk/libgloss-dramfs#1)
# and an install that works with BSD install on macOS (#3)
LIBGLOSS_DRAMFS_VERSION ?= 255d1d28d244387acdd0654de198f9a49b81aa55
# The toolchain is built for riscv32-unknown-elf: config.sub no longer
# accepts an "elf-dramfs" OS. The riscv32-unknown-elf-dramfs-* tool names and
# sysroot directory that the manycore software uses are links to it.
GNU_TUPLE               := riscv32-unknown-elf
NEWLIB_TUPLE            := riscv32-unknown-elf-dramfs

SPIKE_REPO        := riscv-isa-sim
SPIKE_URL         := https://github.com/riscv/riscv-isa-sim.git
SPIKE_PATCH       := spike.patch
SPIKE_GCC_PATCH   := spike-gcc.patch
SPIKE_CSTDINT_PATCH := spike-cstdint.patch
SPIKE_TAG         := v1.1.0

# How many thread you want to use compiling tools
UNAME := $(shell uname)
ifeq ($(UNAME),Linux)
        NUMPROC ?= $(shell grep -c ^processor /proc/cpuinfo)
else ifeq ($(UNAME),Darwin)
        NUMPROC ?= $(shell getconf _NPROCESSORS_ONLN)
        export BINUTILS_TARGET_FLAGS_EXTRA ?= --disable-nls
        HOMEBREW_PREFIX ?= $(shell command -v brew >/dev/null 2>&1 && brew --prefix)
ifneq ($(HOMEBREW_PREFIX),)
        export PATH := $(HOMEBREW_PREFIX)/opt/bison/bin:$(HOMEBREW_PREFIX)/opt/flex/bin:$(HOMEBREW_PREFIX)/opt/m4/bin:$(HOMEBREW_PREFIX)/opt/texinfo/bin:$(PATH)
        export M4 := $(HOMEBREW_PREFIX)/opt/m4/bin/m4
        export SED := $(HOMEBREW_PREFIX)/opt/gnu-sed/bin/gsed
endif
endif

# Only take half as many processors as available
COMPILING_THREADS ?= $(shell echo "($(NUMPROC)+1)/2" | bc)

export PATH:=$(DEPENDS_DIR)/bin:$(PATH)

DEPENDS_LIST=autoconf-2.69 automake-1.14
DEPENDS_URL=https://ftp.gnu.org/gnu/autoconf/autoconf-2.69.tar.xz \
            https://ftp.gnu.org/gnu/automake/automake-1.14.tar.xz 

export RISCV_INSTALL_DIR ?= $(CURDIR)/riscv-install
export RISCV_BIN_DIR ?= $(RISCV_INSTALL_DIR)/bin

export RISCV:=$(RISCV_INSTALL_DIR)
ifneq ($(UNAME),Darwin)
export SED ?= sed
endif
export CC=gcc
export CXX=g++
export PATH
export SHELL:=/bin/bash

APPLY_PATCH  ?= git apply --ignore-whitespace --ignore-space-change
CHECK_PATCH  ?= $(APPLY_PATCH) --check --reverse
QUICK_CLONE  ?= git clone -j $(COMPILING_THREADS) --single-branch --shallow-since=2020-01-01
STABLE_CLONE ?= git clone

# Git version
# Usage: $(call git-version,<1 (major), 2 (minor), 3(patch)>)
git-version = $(shell git --version | awk '{print $$3}' | awk -F. '{print $$$(1)}')

# Checks if git > 2.8
ifeq ($(shell [ $(call git-version,1) -gt 1 ] && \
              [ $(call git-version,1) -gt 2 -o $(call git-version,2) -gt 8 ] && \
              echo 1), 1)
GIT_CLONE ?= $(QUICK_CLONE)
else
GIT_CLONE ?= $(STABLE_CLONE)
endif

define patch_if_new
	$(eval $@_src_root = $(1))
	$(eval $@_patch = $(2))
	$(eval $@_base_patch = $(basename $($@_patch)))
	for p in ${$@_patch}; \
	do \
		echo "Checking if ${$@_base_patch} is applied..."; \
		cd ${$@_src_root}; $(CHECK_PATCH) $$p &> /dev/null && continue; \
		echo "Applying unapplied patch to ${$@_src_root};" \
		cd ${$@_src_root}; $(APPLY_PATCH) $$p &> /dev/null && continue; \
	done
endef

help:
	@cat README.md

checkout-deps: | $(DEPENDS_DIR)
$(DEPENDS_DIR):
	mkdir -p $(RISCV);
	mkdir -p $(DEPENDS_DIR);	
	@echo "====================================="
	@echo "Downloading depends..."
	@echo "====================================="
	@cd $(DEPENDS_DIR) && 		\
	for dep_url in $(DEPENDS_URL); do 	\
		wget $$dep_url;			\
	done

$(TOOLCHAIN_REPO):
	@echo "====================================="
	@echo "Cloning riscv-toolchain repo..."
	@echo "====================================="
	$(GIT_CLONE) -b $(TOOLCHAIN_VERSION) $(TOOLCHAIN_URL) $(TOOLCHAIN_REPO) || \
		echo "riscv-gnu-toolchain already cloned, reusing"

checkout-riscv-gnu-tools: $(TOOLCHAIN_REPO)
	cd $(TOOLCHAIN_REPO) && git submodule update --init --depth 1 $(TOOLCHAIN_MODULES)
	@$(call patch_if_new,$(TOOLCHAIN_REPO)/gcc,$(GCC_PATCH))
	cd $(TOOLCHAIN_REPO)/gcc && $(CHECK_PATCH) $(GCC_PATCH)

# Moves an existing clone to LIBGLOSS_DRAMFS_VERSION too, so changing the
# version takes effect on the next build-libgloss-dramfs. The submodule sync
# picks up a littlefs URL that changed between versions.
checkout-libgloss-dramfs: | $(LIBGLOSS_DRAMFS_REPO)
	cd $(LIBGLOSS_DRAMFS_REPO) && \
		{ git cat-file -e $(LIBGLOSS_DRAMFS_VERSION)^{commit} 2>/dev/null || git fetch origin; } && \
		git checkout $(LIBGLOSS_DRAMFS_VERSION) && \
		git submodule sync --recursive && \
		git submodule update --init --recursive

$(LIBGLOSS_DRAMFS_REPO):
	@echo "====================================="
	@echo "Cloning libgloss-dramfs repo..."
	@echo "====================================="
	git clone $(LIBGLOSS_DRAMFS_URL) $(LIBGLOSS_DRAMFS_REPO)

checkout-llvm: | $(LLVM_REPO)
$(LLVM_REPO):
	@echo "====================================="
	@echo "Cloning llvm-project repo..."
	@echo "====================================="
	$(GIT_CLONE) -b $(LLVM_VERSION) $(LLVM_URL) $(LLVM_REPO) || \
		echo "LLVM already cloned, reusing"

checkout-repos:
	$(MAKE) checkout-riscv-gnu-tools
	$(MAKE) checkout-libgloss-dramfs
	$(MAKE) checkout-llvm

checkout-spike: | $(SPIKE_REPO)
$(SPIKE_REPO):
	@echo "====================================="
	@echo "Cloning riscv-isa-sim repo..."
	@echo "====================================="
	$(GIT_CLONE) -b $(SPIKE_TAG) $(SPIKE_URL) $(SPIKE_REPO) || \
		echo "riscv-isa-sim already cloned, reusing"
	@$(call patch_if_new,$(SPIKE_REPO),$(abspath $(SPIKE_PATCH)))
	@$(call patch_if_new,$(SPIKE_REPO),$(abspath $(SPIKE_GCC_PATCH)))
	@$(call patch_if_new,$(SPIKE_REPO),$(abspath $(SPIKE_CSTDINT_PATCH)))

checkout-all: 
	$(MAKE) checkout-deps
	$(MAKE) checkout-repos
	$(MAKE) checkout-spike

build-deps:
	@echo "====================================="
	@echo "Building depends..."
	@echo "====================================="
	cd $(DEPENDS_DIR) && \
	for dep_tool in $(DEPENDS_LIST); do 	\
		tar xf $$dep_tool.tar.xz &&      \
		cd $$dep_tool	&&	\
		./configure --prefix=$(abspath $(DEPENDS_DIR)) && $(MAKE) && $(MAKE) install; \
		cd ..;	\
	done

configure-riscv-gnu-tools:
	@echo "====================================="
	@echo "Configuring toolchain..."
	@echo "====================================="
	cd $(TOOLCHAIN_REPO) && \
		./configure --prefix=$(RISCV) --disable-linux --with-arch=$(TARGET_ARCH) --with-abi=$(TARGET_ABI) \
			--with-isa-spec=$(TARGET_ISA_SPEC) --disable-gdb --with-tune=bsg_vanilla_2020 \
			--enable-strip

build-riscv-gnu-tools: configure-riscv-gnu-tools
	@echo "====================================="
	@echo "Building toolchain..."
	@echo "====================================="
	# The compilers themselves are built without debug info, and installed
	# stripped (--enable-strip): with debug info, GCC's build tree alone is
	# over 4 GB.
	CFLAGS=-O2 CXXFLAGS=-O2 \
	$(MAKE) -C $(TOOLCHAIN_REPO) -j $(COMPILING_THREADS) CFLAGS_FOR_TARGET_EXTRA=$(TARGET_CFLAGS) \
		NEWLIB_TARGET_FLAGS_EXTRA="$(NEWLIB_FLAGS)"
	$(MAKE) install-dramfs-links
	$(MAKE) build-libgloss-dramfs

# riscv32-unknown-elf-dramfs-<tool> -> riscv32-unknown-elf-<tool>, and the
# same for the sysroot directory.
install-dramfs-links:
	cd $(RISCV)/bin && for t in $(GNU_TUPLE)-*; do \
		case $$t in $(NEWLIB_TUPLE)-*) continue;; esac; \
		ln -sf $$t $(NEWLIB_TUPLE)-$${t#$(GNU_TUPLE)-}; \
	done
	ln -sfn $(GNU_TUPLE) $(RISCV)/$(NEWLIB_TUPLE)

# Newlib syscalls + DRAM filesystem. Installed into the toolchain sysroot so
# the headers (dramfs/, littlefs/), libgloss_dramfs.a and dramfs_mklfs land
# where the compiler and Makefile.builddefs already look.
build-libgloss-dramfs: PATH:=$(RISCV_BIN_DIR):$(PATH)
build-libgloss-dramfs: checkout-libgloss-dramfs
	@echo "====================================="
	@echo "Building $(LIBGLOSS_DRAMFS_REPO)..."
	@echo "====================================="
	rm -rf $(LIBGLOSS_DRAMFS_REPO)/build
	mkdir -p $(LIBGLOSS_DRAMFS_REPO)/build
	# config.sub rejects the "elf-dramfs" OS field, so configure for the
	# plain elf triple and name the -dramfs- tools explicitly.
	# configure links a test program, which fails once a previous build has
	# installed dramfs as libgloss.a (below): it needs symbols that only a
	# dramfs linker script defines. -nostdlib keeps libgloss out of that link.
	cd $(LIBGLOSS_DRAMFS_REPO)/build && \
		../configure --prefix=$(RISCV)/$(NEWLIB_TUPLE) --host=riscv32-unknown-elf \
			CC=$(NEWLIB_TUPLE)-gcc AR=$(NEWLIB_TUPLE)-ar \
			LD=$(NEWLIB_TUPLE)-ld SIZE=$(NEWLIB_TUPLE)-size \
			LDFLAGS=-nostdlib
	$(MAKE) -C $(LIBGLOSS_DRAMFS_REPO)/build -j1 all install
	# gcc's default link spec always adds -lgloss. Point it at dramfs (as the
	# old newlib fork did) instead of upstream newlib's riscv libgloss, whose
	# ecall-based syscalls (access, getcwd, ...) the manycore cannot service;
	# a syscall dramfs lacks is then a link error rather than a runtime trap.
	cp $(RISCV)/$(NEWLIB_TUPLE)/lib/libgloss_dramfs.a $(RISCV)/$(NEWLIB_TUPLE)/lib/libgloss.a
	cp $(RISCV)/$(NEWLIB_TUPLE)/lib/libgloss_dramfs.a $(RISCV)/$(NEWLIB_TUPLE)/lib/libgloss_nano.a

install-gcc: checkout-riscv-gnu-tools
	$(MAKE) build-riscv-gnu-tools

build-spike:
	@echo "====================================="
	@echo "Building $(SPIKE_REPO)..."
	@echo "====================================="
	cd $(SPIKE_REPO) && \
		./configure --prefix=$(RISCV) --enable-commitlog
	$(MAKE) -C $(SPIKE_REPO)
	$(MAKE) -C $(SPIKE_REPO) install

build-llvm:
	@echo "====================================="
	@echo "Building $(LLVM_REPO)..."
	@echo "====================================="
	$(MAKE) -f ../mk/Makefile.llvminstall llvm-install LLVM_DIR=$(LLVM_REPO) RISCV=$(RISCV) COMPILING_THREADS=$(COMPILING_THREADS)

build-all: checkout-all
	$(MAKE) build-deps 
	$(MAKE) build-riscv-gnu-tools 
	$(MAKE) build-spike
	$(MAKE) build-llvm

rebuild-newlib: PATH:=$(RISCV)/bin:$(PATH)
rebuild-newlib:
	$(MAKE) -C $(TOOLCHAIN_REPO)/build-newlib
	$(MAKE) -C $(TOOLCHAIN_REPO)/build-newlib install

install-with-builds: 
	$(MAKE) checkout-all 
	$(MAKE) build-all

install-clean: 
	$(MAKE) install-with-builds 
	$(MAKE) clean-builds

clean-builds:
	rm -rf $(DEPENDS_DIR)
	rm -rf $(TOOLCHAIN_REPO)
	rm -rf $(LIBGLOSS_DRAMFS_REPO)
	rm -rf $(LLVM_REPO)
	rm -rf $(SPIKE_REPO)

clean-llvm:
	rm -rf $(LLVM_REPO)/llvm-src
	rm -rf $(LLVM_REPO)/llvm-build

clean-install:
	rm -rf $(RISCV)

clean-all:
	$(MAKE) clean-builds
	$(MAKE) clean-install

installs:
	sudo apt-get install autoconf automake libtool curl gawk bison flex texinfo gperf \
		sed autotools-dev libmpc-dev libmpfr-dev libgmp-dev build-essential
