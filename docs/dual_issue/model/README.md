# Dual-issue performance model

A static model of the vanilla core's issue timing, used to estimate what each pairing rule is worth. It is not an RTL simulation. See `../HANDOFF.md` section 6 for results and caveats.

## Run

Needs only Python 3. Every script changes into this folder itself, so it can be run from anywhere.

```
python3 cost.py        # main table: single issue, int;FP, +FLW, +bump, +FSW, two FLWs, ...
python3 plan.py        # build order by marginal gain (local data)
python3 plan.py 32     # same with remote loads at 32 cycles (DRAM data)
python3 relax2.py      # every candidate relaxation and the latency changes
python3 perloop.py     # per-loop breakdown on the full retuned corpus
```

Scripts that read listings from the repository (`timing.py`, `resched.py`, `resched2.py`, `flw.py`, `flw2.py`, `oracle.py`) look for it in `BSG_MANYCORE_DIR`, defaulting to three levels up.

## Files

| File | What it does |
|---|---|
| `pairs.py` | Parses `objdump -d -M numeric,no-aliases` output, classifies instructions, finds innermost loops, counts pairable slots. Also runs standalone on any listing: `python3 pairs.py -v file.dis` |
| `timing.py` | Cycle model for a fixed instruction order: latencies from the stall and forwarding logic, pairs issue as a unit, pairs must sit in one 4-word line |
| `resched.py` | Dependency views (registers kept or renamed), greedy list scheduler, best-order search per machine |
| `resched2.py` | Adds movable pointer bumps (displacement adjusted) and alignment sensitivity |
| `relax.py` | Machine definitions (`MACH`) as pairing predicates, adjustable latencies (`LATCFG`), `evaluate()` |
| `cost.py`, `plan.py`, `relax2.py`, `relax_lat.py`, `bump.py`, `bump2.py`, `perloop.py` | Experiment drivers built on `relax.py` |
| `flw.py`, `flw2.py`, `oracle.py` | Earlier experiments on code as compiled; superseded, kept for reference |
| `k/kernels.c`, `acc/red.c` | Kernel sources written for the study |
| `k/`, `obj/`, `acc/`, `tuned/` | Disassembly corpora (`*.dis`); `tuned/` is the retuned-flow corpus the headline numbers use |
| `build_corpus.sh` | Regenerates the corpora (needs a RISC-V GCC) |

## Adding a pairing rule

A machine is a predicate `pair(a, b)` over two parsed instructions, `a` older. Add it to `MACH` in a driver (see `cost.py`), then call `evaluate()`. Instruction fields: `k` (class: `alu`, `load`, `store`, `flw`, `fsw`, `fp`, `fp2int`, `int2fp`, `fdiv`, `mul`, `div`, `branch`, `jump`, `csr`, `sys`), `m` (mnemonic), `rd`, `srcs`.

## Limits

- Loop bodies are treated as straight lines and are not weighted by trip count.
- Local-data latencies unless `plan.py` is given a remote latency.
- The scheduler is greedy; a production scheduler may find better orders.
- Corpora were built with stock GCC 13.2, not the group's GCC 9.2 fork.
