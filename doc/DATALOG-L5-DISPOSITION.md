# Datalog L5 disposition

Status: **DEFERRED for the shen-lua L1–L4 campaign.** The pinned shen-jit
v0.20 implementation has a correct serial engine, but its `run-parallel`
entrypoint cannot be ported as a serial substitution without changing its
observable contract. The serial fallback is still a useful, explicit future
entrypoint.

## Oracle evidence

The pinned v0.20 oracle was run from its repository root.

```text
shen-jit eval -m datalog -l tests/datalog-generate.shen \
  -l tests/datalog_parallel.shen
150 checks, 0 failed

shen-jit eval -m datalog -l tests/datalog-generate.shen \
  -l tests/datalog.shen
8874 checks, 0 failed
```

The first command covers partitioned runs, join-isolate runs, whole-run
fallbacks, generated programs, failure handling, adaptive plans and runs
where the number of requested isolates exceeds the number of keys. The second
command covers the serial engine against its naive reference, typed values,
fixed-point rounds, add/remove, aggregates, overflow and generated programs.

## Actual isolation surface

`lib/datalog.shen` contains two independent parallel plans.

1. `run-parts` calls `isolate.spawn-each` at the `part-databases` definition.
   Each worker receives a shared prepared program, a copied fact partition and
   a channel sender. Workers run `datalog.run (datalog.use Shared) Facts`.
   Their databases are copied back as bytes, indexes are cleared, and
   `gather-parts` merges the replies by partition index.
2. `run-joined` calls `isolate.spawn-each` at the `join-isolate` definition.
   Every worker owns a full database. Each recursive round sends derived tuples
   to every other worker through a channel grid. The next round starts only
   after every worker reports its derived tuples and merge count.

Both plans also use `channel.new`, `channel.sender`, `channel.send`,
`channel.receive`, `channel.receive-any`, `channel.close` and
`isolate.monitor`. Failure handling uses `shen-jit.on-error` to close channels
and `isolate.kill` to stop already-started workers before the error is raised.
`datalog.share` uses `isolate.share`, and `datalog.use` reconstructs the shared
program inside a worker. The shared value includes prepared kernels, plans and
interning state that cannot be represented by an ordinary Shen closure.

`parallel` is not a hidden dependency of the datalog module. The datalog
module directly references the isolate and channel primitives, and its
`parallel` property records the prepared shared program. A partial port that
only supplies the `parallel` library would therefore fail at `run-parallel`.

## Why a serial substitution is not equivalent

The following are observable constraints tested by the oracle.

- Partition execution returns a database assembled in partition order. A
  serial loop can reproduce tuples, but it cannot reproduce the worker
  failure boundary or the copied-database behavior.
- Join execution synchronizes after every recursive round. A serial fold that
  immediately consumes derived tuples changes the round and derivation
  counters exposed by `datalog.stats`.
- A worker cannot compile or install a kernel. `share` must prepare the
  program before spawning, and `use` must reject an unshared or incompatible
  value.
- Worker closures do not cross isolates. Functions are named targets with the
  declared arity, and captured closures are rejected.
- On an error, no later partition starts, already-started workers are killed,
  channels are closed, and the first failure in input order is reported.
- Partitioning is refused for negation, aggregates, records, equivalences,
  keyed relations, non-scalar columns, mismatched key types, derived-key
  changes and rules that construct strings. Join isolation has additional
  restrictions on string construction and relation shape.
- `N = 1` explicitly selects `datalog.run`, while an unsupported partition or
  join plan falls back to the whole serial run. This fallback is a semantic
  decision made by `partition`, rather than a replacement implementation of
  the parallel path.

## Disposition and future entrypoints

Do not claim L5 complete on the current shen-lua runtime. Keep the upstream
module deferred until an isolate/channel runtime and a byte-compatible shared
program representation exist.

When the serial datalog port is integrated, expose an explicit
`datalog.run-serial` entrypoint as an alias of the ordinary fixed-point
`datalog.run`. It should preserve `datalog.partition` diagnostics and return
the same database and stats as `datalog.run`. `datalog.run-parallel` should
remain unavailable or raise a clear capability error when isolates are absent.

The serial entrypoint is suitable for qualification and library users who do
not require parallel execution. It must not be presented as an implementation
of `run-parallel`, and the upstream `datalog_parallel.shen` suite must remain a
deferred capability test until isolation is implemented.
