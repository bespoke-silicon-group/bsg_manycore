BSG_ELF_DEFAULT_DATA_LOC = SHARED
BSG_NEWLIB = 1
bsg_tiles_X = 1
bsg_tiles_Y = 1
MAX_CYCLES=1000000000

all: main.run

OBJECT_FILES=main.o
IN_FILES=hello.txt lines.txt dir
# 32 KiB image and 16 descriptors, so filling both is quick
LFS_BLOCK_SIZE = 128
LFS_BLOCK_COUNT = 256
DRAMFS_MAX_FDS = 16

include ../Makefile.include

main.riscv: $(LINK_SCRIPT) $(OBJECT_FILES) $(SPMD_COMMON_OBJECTS) $(BSG_MANYCORE_LIB) crt.o
	$(RISCV_LINK) $(OBJECT_FILES) $(SPMD_COMMON_OBJECTS) -L. -l:$(BSG_MANYCORE_LIB) -o $@ $(RISCV_LINK_OPTS)

main.o: Makefile

include ../../mk/Makefile.tail_rules
