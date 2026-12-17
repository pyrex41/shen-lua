# Performance history

`bench/ab/run.py` writes one JSON record per implementation and tuning variant
under `runs/<machine>/<series>/<commit>-<impl>-<tuning>.json`. The records contain the workload
samples, kernel and LuaJIT provenance, and the environment's JIT setting.
`OUT/results.jsonl` remains the raw interleaved output used by `agg.py`.

Set `PERF_BASE_JIT_TUNING` and `PERF_NEW_JIT_TUNING` to compare two tuning
variants on the same checkout without overwriting either record. Trace counts
are intentionally left null unless a run captures LuaJIT's
`-jv` stream. The parser counts numbered trace lines, `[TRACE --- ... NYI]`
and blacklisted abort lines, and `[TRACE flush]` events. The raw output path is
recorded so those counts can be audited without confusing an uninstrumented run
with a measured one.
