#!/bin/bash
# usage: build.sh <build dir> <v directory of a bsg_manycore tree> [extra simulator arguments]
# Builds the single-tile testbench (tile_tb.sv) around the RTL in <v directory>: <build dir>/sim.
# The Makefile calls this; see README.md.
# Environment: BASEJUMP_STL_DIR, HARDFLOAT_DIR, SIM = verilator (default) or vcs,
#              VERILATOR or VCS (the command), JOBS (default 8).
set -e
here=$(cd "$(dirname "$0")" && pwd)
dir=$1; V=$2; shift 2
: "${BASEJUMP_STL_DIR:?set BASEJUMP_STL_DIR}" "${HARDFLOAT_DIR:?set HARDFLOAT_DIR}"
BSG=$BASEJUMP_STL_DIR; HF=$HARDFLOAT_DIR
mkdir -p "$dir"
sed -e "s|@BSG@|$BSG|g" -e "s|@V@|$V|g" -e "s|@HF@|$HF|g" "$here/files.f.in" > "$dir/files.f"
# the dual-issue counters and checks only bind to a core that has dual issue
dual=""; [ -f "$V/vanilla_bean/dual_issue_pair.sv" ] && dual="$here/dual_cov.sv +define+TILE_TB_DUAL_ISSUE"
# and what came later is only watched where the RTL has it: the first of two instructions
# leaving ID by itself, the second write port of the FP regfile (FLW pairs), FSW pairs, pointer bumps
grep -q id_first_done_r "$V/vanilla_bean/vanilla_core.sv" && dual="$dual +define+TILE_TB_DUAL_FIRST"
grep -q float_rf_w2en "$V/vanilla_bean/vanilla_core.sv" && dual="$dual +define+TILE_TB_FP_W2"
# and an FSW in front of an FP instruction (level 3)
grep -q id_fsw_first "$V/vanilla_bean/vanilla_core.sv" && dual="$dual +define+TILE_TB_FSW_PAIR"
# and a pointer bump with an FLW or FSW (level 4)
grep -q id_bump "$V/vanilla_bean/vanilla_core.sv" && dual="$dual +define+TILE_TB_BUMP"
# Verilator looks for modules in +incdir+ directories as well, so they name this tree only.
inc="+incdir+$BSG/bsg_misc +incdir+$BSG/bsg_cache +incdir+$BSG/bsg_noc +incdir+$BSG/bsg_tag +incdir+$BSG/bsg_fpu
     +incdir+$V +incdir+$V/vanilla_bean +incdir+$HF/source +incdir+$HF/source/RISCV"
if [ "${SIM:-verilator}" = vcs ]; then
  # four-state, with the X checks of xcheck.sv
  ${VCS:-vcs} -full64 -sverilog -assert svaext -timescale=1ns/1ps -top tile_tb -Mdir="$dir/csrc" -o "$dir/sim" \
    $inc -f "$dir/files.f" "$here/tile_tb.sv" "$here/xcheck.sv" $dual "$@" > "$dir/build.log" 2>&1 \
    || { tail -30 "$dir/build.log" | cut -c1-300; echo "BUILD FAILED ($dir/build.log)"; exit 1; }
else
  ${VERILATOR:-verilator} --binary --timing --assert -Wno-fatal -Wno-WIDTH -Wno-UNOPTFLAT -Wno-CASEINCOMPLETE \
    -Wno-PINMISSING -Wno-UNSIGNED -Wno-CMPCONST -Wno-TIMESCALEMOD -Wno-MULTIDRIVEN -Wno-LATCH \
    -Wno-SELRANGE -Wno-WIDTHCONCAT -Wno-UNUSED -Wno-IMPLICIT -Wno-ASCRANGE -Wno-SYMRSVDWORD \
    -O2 -j "${JOBS:-8}" --top-module tile_tb -Mdir "$dir" -o sim \
    $inc -f "$dir/files.f" "$here/tile_tb.sv" $dual "$@" > "$dir/build.log" 2>&1 \
    || { tail -30 "$dir/build.log" | cut -c1-300; echo "BUILD FAILED ($dir/build.log)"; exit 1; }
fi
test -x "$dir/sim"
