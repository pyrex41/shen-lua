# THORN Steamroller experiment

Use a clean shen-jit checkout at PR 28 commit
`13c5eca21ee29ffe6ce2c75edf09e4a0cf5ba6ae` with
`.deps/kernel/lib/thorn` populated from 43.9. From the shen-lua root run

```sh
SHEN_THORN_ROOT=../shen-jit-thorn python3 bench/thorn/compare.py
```

The driver rotates five orders in fresh processes. It times the inner search
reported by THORN, excluding loading and specialization. It deletes the previous
proof before each run, requires 5,088,693 logical inferences, and checks the full
proof against the Wasm reference after bijectively renaming generated c/f/x
identifiers by first occurrence. The installer consumes different numbers of
gensyms between database creation and query construction. All other text,
including Var numbers and proof steps, must match.

The Lua probe is private to the benchmark process. It adapts the ten operations
needed by this problem, binds literal Lua functions in generated KL under
private symbols, and snapshots the lambda property separately from the direct
binding because Lua optimizes `fn`. Both upstream identity guards still run.
The probe checks activation inside search and requires positive hits and
cache release for the cached variant. It makes no general compatibility claim
for integer ranges, pvar management, other databases or impure goals.
No upstream source is modified. Never load the probe into an application.
