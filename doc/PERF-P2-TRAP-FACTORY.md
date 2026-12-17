# P2 trap-error factory trial

`SHEN_TRAP_FACTORY` is an opt-in compiler path. With `on`, the protected
expression is compiled into a chunk-level `KC` factory and passed directly to
`pcall`. The default path retains the per-execution Lua closure. The path is
only active inside a compiled defun, and the existing peephole remains first.

The focused semantic gates are `error_robustness_spec.lua` and
`stack_segments_spec.lua`. The generated-code check is:

```sh
SHEN_TRAP_FACTORY=on luajit -e '... C.cdefun ...; assert(source:find("pcall%(KC%["))'
```

The repeatable workload is:

```sh
for mode in off on; do
  SHEN_TRAP_FACTORY=$mode luajit bench/trap_factory.lua 3
done
```

The trial must be repeated on x86 and arm64 with LuaJIT trace output before
enabling it by default. A value-lookup peephole benchmark is not evidence for
this path because it bypasses `pcall` entirely.

On the local arm64 host, three samples of the workload gave an off-mode best
of `0.195006s` and an on-mode best of `0.004779s`. With `-jv`, the off mode
showed repeated `FNEW` and blacklisted traces in `p2-trap`, while the on mode
removed those p2-trap FNEW aborts. These numbers are directional evidence only
until the x86 and long-running matrix is complete.
