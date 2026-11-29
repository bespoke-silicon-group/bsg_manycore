#!/bin/sh
# Rebuilds the disassembly corpora used by the model. The .dis files are already
# checked in next to this script, so this is only needed to change kernels or flags.
#
# Needs: riscv64-unknown-elf-gcc (Ubuntu: gcc-riscv64-unknown-elf) and, for the repo
# programs, C library headers (Ubuntu: picolibc-riscv64-unknown-elf).
# Stock GCC has no -mtune=bsg_vanilla_2020, so "rocket" stands in for a single-issue tune.
set -e
cd "$(dirname "$0")"
BSG=${BSG_MANYCORE_DIR:-../../..}
GCC=riscv64-unknown-elf-gcc
DIS="riscv64-unknown-elf-objdump -d -M numeric,no-aliases"
ARCH="-march=rv32imaf -mabi=ilp32f -ffast-math -fno-common -ffreestanding -std=gnu99"
TUNED="-O2 -funroll-loops -fvariable-expansion-in-unroller --param max-variable-expansions-in-unroller=2 -mtune=rocket"

# k/: kernels.c, single-issue and dual-issue tunes, with and without unrolling
for tune in rocket sifive-7-series; do for u in "" "-funroll-loops"; do
  tag=$tune$(echo $u | tr -d ' ')
  $GCC $ARCH -O2 -mtune=$tune $u -c k/kernels.c -o k/kernels.$tag.o && $DIS k/kernels.$tag.o > k/kernels.$tag.dis
done; done

# acc/: accumulator-splitting sweep on the two reductions in red.c
$GCC $ARCH -O2 -mtune=rocket -funroll-loops -c acc/red.c -o acc/red.u.o && $DIS acc/red.u.o > acc/red.u.dis
for n in 1 2 3 4; do
  $GCC $ARCH -O2 -mtune=rocket -funroll-loops -fvariable-expansion-in-unroller --param max-variable-expansions-in-unroller=$n \
       -c acc/red.c -o acc/red.p$n.o && $DIS acc/red.p$n.o > acc/red.p$n.dis
done

# tuned/: the "retuned flow" corpus (unrolled, three accumulators)
$GCC $ARCH $TUNED -c k/kernels.c -o tuned/kernels.o && $DIS tuned/kernels.o > tuned/kernels.dis
$GCC $ARCH $TUNED -c acc/red.c   -o tuned/red.o     && $DIS tuned/red.o     > tuned/red.dis

# obj/ and tuned/: FP programs from the repo that build without the group's toolchain
INC="-I $BSG/software/spmd/common -I $BSG/software/bsg_manycore_lib -I /usr/lib/picolibc/riscv64-unknown-elf/include"
DEFS="-Dbsg_tiles_X=4 -Dbsg_tiles_Y=4 -Dbsg_global_X=16 -Dbsg_global_Y=8 -Dbsg_group_size=16 -Dbsg_pods_X=1 -Dbsg_pods_Y=1 -Dnum_pods_X=1 -Dnum_pods_Y=1 -DVCACHE_BLOCK_SIZE_WORDS=8 -DBARRIER_RUCHE_FACTOR_X=3 -DIO_X_INDEX=16 -DIO_Y_INDEX=0"
for p in dot_product l2_norm kmean float_vector harmonic_mean fma_c; do
  src=$BSG/software/spmd/$p/main.c
  for tune in rocket sifive-7-series; do
    $GCC $ARCH -O2 -mtune=$tune $INC -I $BSG/software/spmd/$p $DEFS -c $src -o obj/${p}_main.$tune.o && $DIS obj/${p}_main.$tune.o > obj/${p}_main.$tune.dis
  done
  $GCC $ARCH $TUNED $INC -I $BSG/software/spmd/$p $DEFS -c $src -o tuned/$p.o && $DIS tuned/$p.o > tuned/$p.dis
done
rm -f k/*.o acc/*.o obj/*.o tuned/*.o
