# Serial datalog entrypoint qualification

Status: **blocked at source loading on 8591b58**.

The ordinary fixed-point engine is independently useful. The pinned upstream
module descriptor is:

```text
(shen.module
  (version 1)
  (name datalog)
  (requires native)
  (sources tc- "datalog.shen"))
```

The descriptor and `datalog.shen` source are not present under
`vendor/shen-jit-v0.20` in this checkout. The existing loader therefore fails
before evaluation, with the verified error:

```text
vendor/shen-jit-v0.20/datalog.shenmod: No such file or directory
```

Adding only the descriptor would still be insufficient. The source imports
`shen-jit` and `struct` and calls the following runtime families during the
ordinary serial path:

- native bit and shift operations, 32-bit bounds and integer conversion
- byte storage and 32/64-bit loads and stores
- generated kernel assembly, installation and lookup
- dictionary helpers and tuple/index storage
- struct/defstruct support

The source also defines `datalog.run-parallel`, `datalog.share` and
`datalog.use` in the same source group. A loader can evaluate the source only
after providing those names or a source split. Loading the serial definitions
without defining the parallel names would be an unverified source mutation and
is not accepted as an L5 result.

## Oracle serial evidence

The upstream v0.20 executable was run with its complete module and source
closure:

```text
shen-jit eval -m datalog \
  -l tests/datalog-generate.shen -l tests/datalog.shen
8874 checks, 0 failed
```

The representative serial coverage includes reachability, recursive joins,
naive-versus-fixed-point comparisons, aggregates, add/remove, 32-bit overflow
and generated programs. This proves the upstream serial semantics, but does
not qualify shen-lua until the source and required primitive ABI are vendored.

## Entry-point disposition

Do not add a misleading `datalog.run-serial` alias yet. Once the source group
and ABI are available, qualify it as an explicit alias of `datalog.run` and
run the serial test suite above against the shen-jit oracle. Keep
`datalog.run-parallel` unavailable or capability-gated until isolate and
channel support exists.
