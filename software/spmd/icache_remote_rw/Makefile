bsg_tiles_X = 2
bsg_tiles_Y = 1

all: main.run

include ../Makefile.include

RISCV_GCC_EXTRA_OPTS += -DICACHE_ENTRIES=$(BSG_MACHINE_ICACHE_ENTRIES) -DICACHE_BLOCK=$(BSG_MACHINE_ICACHE_BLOCK_SIZE_WORDS)

RISCV_LINK_OPTS = -march=rv32imaf -nostdlib -nostartfiles

main.o: Makefile

main.riscv: $(LINK_SCRIPT)  main.o 
	$(RISCV_LINK)  main.o -o $@ $(RISCV_LINK_OPTS)


include ../../mk/Makefile.tail_rules
