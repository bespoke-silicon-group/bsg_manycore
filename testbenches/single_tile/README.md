# Single-tile testbench

One `bsg_manycore_tile_compute_mesh` and nothing else. The testbench (`tile_tb.sv`) plays
the rest of the machine: a host that loads and starts the tile, and a memory model that
answers its remote requests. It can change the timing of everything the tile sees: response
latency, jitter, order, bursts, back-pressure, how much of the program is in the icache,
host traffic, interrupts. A program must compute the same thing whatever the timing, and
that is what the checks here are built on.

The simulator builds in seconds and runs a program in milliseconds, so thousands of random
programs, each under a dozen timing conditions, take minutes.

## Use

    make test                      # build, then the three checks below
    make random N=2000             # more random programs per mode (default 300)
    make test REF=origin/master    # also build that revision's RTL and compare with it
    make mutants                   # do the checks catch bugs put into the dual-issue logic?

It needs Verilator 5 (or VCS, with `SIM=vcs`) and Python 3. There is no RISC-V toolchain
involved: programs are generated as machine code. `BASEJUMP_STL_DIR` defaults to
`../basejump_stl` next to this repository and `HARDFLOAT_DIR` to `imports/HardFloat`.
Everything is written to `build/`.

## The checks

- **`make random`** (`run.py`). `rv.py` generates RV32IMAF programs: integer and FP
  arithmetic, local and remote loads and stores, AMOs, LR, fences, CSR accesses, FDIV,
  branches, calls and loops, and in two of the five modes trace and remote interrupts, also
  nested. Each program runs under 5 to 17 timing conditions. Every run must end without an
  error, a failed assertion or a timeout, with no credit outstanding and both scoreboards
  empty, and the registers and memory that the program dumps at its end must be the same
  under every timing condition. (Where remote interrupts arrive at fixed cycles, the handler
  runs at another place of the program when the core is faster, and the icache refills its
  lines in another order: there the instruction fetches are left out of the comparison of
  requests.)
- **`make cases`** (`cases.py`). 427 directed programs for situations that random programs
  rarely reach: a remote interrupt arriving in each of 128 consecutive cycles, the trace
  interrupt enabled by a CSR instruction that waits for a slow load, an icache that starts
  empty and refills slowly, a line of code rewritten by the host under the running core, a
  freeze in mid-stream, a credit limit of 1 under back-pressure, forced load responses while
  FLWs from DMEM keep the write port busy. Each has an expected
  result. In 140 of them the stream of instructions is FLWs and FP instructions in turn, in
  44 FSWs and FP instructions, in 61 pointer bumps (an FLW or FSW and the ADDI that bumps its
  base register); the FSW streams also load two of the stored values back and check them.
- **`make xinit`** (`xinit.py`, Verilator only). The runs are repeated from random initial
  values instead of zeros and must print the same, cycle for cycle. A result that depends on
  a variable nobody initialized can differ from one simulator to the next. A four-state
  simulator shows many such dependences as X, but it can also be optimistic about them, so
  this check and a VCS run with `xcheck.sv` complement each other. `make xinit` takes 20
  programs; `python3 xinit.py <first seed> <count>` takes any others.

With **`REF=<git revision>`** the RTL of that revision is built under the same testbench,
and it must print exactly what this tree prints: every traced instruction, register write
and request, with its cycle number. That is the check for a change that should not alter
behaviour, such as a refactoring or a feature that is off by default.

With `SIM=vcs` the build is four-state and includes `xcheck.sv`, which stops the run if the
core acts on an X after reset. Two simulators can be compared in the same way as two
revisions:

    make                                   # Verilator, in build/
    make SIM=vcs BUILD=$PWD/build_vcs      # VCS, in build_vcs/
    python3 run.py plain 1 300 --ref build_vcs/new/sim
    python3 cases.py --ref build_vcs/new/sim

## Dual issue

The tree is built five times: with dual issue off (`build/new`), with an integer
instruction and the FP instruction after it issued together (`build/on1`,
`+define+BSG_VANILLA_DUAL_ISSUE=1`), with an FLW and the FP instruction after it issued
together as well (`build/on2`, `=2`), with an FSW and the FP instruction after it too
(`build/on3`, `=3`), and with an FLW or FSW and the ADDI that bumps its base register
(`build/on4`, `=4`). Every check runs on all five. Dual issue changes when
things happen but not what happens, so for every program and timing condition a build with
dual issue on must leave the same final state, send the same sequence of requests to the
network, write the same sequence of values to every register and, where no remote
interrupt comes in between, take the same number of trace interrupts as the build with it
off. The generator makes many instructions that can be issued together, and others that look
alike and must not be (`s_pair` to `s_trace_toggle` in `rv.py`; the ones with an FLW in
front are `s_flw_pair` to `s_flw_pair_use`, those with an FSW in front `s_fsw_pair` to
`s_fsw_alone`, the pointer bumps `s_bump_run` to `s_bump_near`, with x25 as the pointer).

The two instructions of a pair go into ID together, and the first one leaves by itself when
only the second has to wait. So a pair does not wait in ID longer than its two instructions
would one after the other. Nine of the directed cases (`first-...`) hold the core to that
where it matters most, a load or an FSW in front of an FP instruction that waits, with the
load an integer one or an FLW and the data in the DRAM, in DMEM or in both, and pointer
bumps back to back: with dual issue on they may not take more cycles than with it off. (A
pointer bump leaves ID as one: it waits for the ADDI's destination where single issue would
let the load or store go first, which `bump-waw-int` shows.) (A program can still take a cycle or two more
with dual issue on. A load response from the network that is not forced is written in a
cycle in which nothing else writes, and pairs leave fewer of those.)

`dual_cov.sv` counts what happened to pairs (issued, stalled for each reason, flushed, in ID
or EXE when an interrupt was taken, at each place in a line, with an FLW, writing through
both ports of the FP regfile, the first instruction leaving by itself, and so on); the sums
are the `dualcov` lines, one per level. The first number is pairs issued, and the checks fail
if it is 0, because then they have compared nothing; at level 2 they also fail if no FLW pair
left ID together (counters 27 and 28), at level 3 if no FSW pair did (44 and 45), and at level
4 if no pointer bump was issued (47). The FLW and FSW pairs and the bumps come beside the
other snippets of a program, not in place of some of them, so the integer;FP pairs are as
frequent as without them. A few rare events of level 1 are less frequent than in programs without FLW pairs (a
forced integer response while a pair is in EXE: 42 against 179 in 200 programs of `plain`);
raise N to see more of them.

`make mutants` (`mutants.py`) tests the tests: it puts 111 bugs into the dual-issue logic,
one at a time, and expects `run.py` to notice each, or else `cases.py`. 110 are noticed; the
last one cannot change behaviour. Most are built at level 2; the three that break the FP
write port that the FPU shares with the loads are built at level 1, the eleven in FSW pairs at
level 3 and the eighteen in pointer bumps at level 4.

The icache's pair marks have their own unit test in `../icache`, and the FP register file's
two write ports theirs in `../regfile`.

## Reading the output

    mode plain pairs 6 seeds 1..300: 0 programs with findings
    cycles: new 28198525  ref 28198525  on1 28093181  on2 28048666
    dualcov on1: 193471 546230 1724 ...
    dualcov on2: 329331 1210540 4231 ...

`cycles` is the sum of the finish cycles over all runs, per simulator. A program with
findings is listed with the timing condition and what differed, and its files stay in
`build/runs/<mode>_<seed>` (`prog.hex` and the plusargs of each condition are enough to
rerun it by hand; `+trace +verbose` prints every instruction, register write and request).
`make` fails if anything has findings.

## Files

- `tile_tb.sv`: the testbench; its plusargs are listed at the top. Modules bound into the
  core print the traces, check the end-of-run invariants and count events (`+cov`).
- `rv.py`: a small RV32IMAF assembler and the random program generator.
- `run.py`, `cases.py`, `xinit.py`: the three checks.
- `xcheck.sv`: the four-state checks for VCS.
- `dual_cov.sv`, `mutants.py`: the dual-issue counters and the mutation check.
- `build.sh`, `files.f.in`: build one simulator from a `v/` directory.

## Limits

One tile with the parameters of a 16x8 pod. The tile's own router is part of it, but there
is no network of tiles around it, no vcache and no second core: the testbench models all of
that. The timing is that of the modeled environment, not of a machine.
