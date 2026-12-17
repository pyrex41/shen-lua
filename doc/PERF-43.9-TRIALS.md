# Kernel 43.9 performance trials

The performance workflow on this branch uses `SHEN_KERNEL=43.9` and gives
each interleaved side a distinct kernel and FASL cache under `OUT`.
Performance records also include the side's tuning and trap-factory setting in
their filenames, so default and opt-in runs cannot overwrite one another.

The executable matrix runs on `ubuntu-24.04` and `ubuntu-24.04-arm`. Each row
performs three cold boots, five warm boots, three end-to-end `bench.lua` runs,
one sustained list-builder run and a separate trace-only boot plus sustained
run. The trace-only series has no timing samples.

The local arm64 representative run on 2026-12-17 used the same commands with
one sustained sample per side. Results were:

| trial | default/off | opt-in | interpretation |
|---|---:|---:|---|
| P1 hot tuning, list builders wall | 22.205s | 24.041s | one sample regressed, so no default change |
| P2 trap factory, list builders wall | 28.074s | 21.921s | promising, requires repeated x86 and arm64 runs |
| P2 trace-only boot | 3,094 traces, 755 aborts, 2 flushes | 3,229 traces, 678 aborts, 1 flush | diagnostic only |

The 43.9 strict certification run passed 159/159 with native dispatch 190,
intentional hook dispatch 4 and fallback 0. The focused P2 suites passed 173/173
and 61/61.

Reproduce the local P1 and P2 sustained rows with:

```sh
SHEN_KERNEL=43.9 PERF_BASE_JIT_TUNING=default PERF_NEW_JIT_TUNING=hot \
  PERF_MACHINE=arm64-local PERF_SERIES=43-9-local-p1 OUT=/tmp/perf439-p1 \
  BASE="$PWD" NEW="$PWD" python3 bench/ab/run.py sustained 1
SHEN_KERNEL=43.9 PERF_BASE_JIT_TUNING=default PERF_NEW_JIT_TUNING=default \
  PERF_BASE_TRAP_FACTORY=off PERF_NEW_TRAP_FACTORY=on \
  PERF_MACHINE=arm64-local PERF_SERIES=43-9-local-p2 OUT=/tmp/perf439-p2 \
  BASE="$PWD" NEW="$PWD" python3 bench/ab/run.py sustained 1
```
