# Foundation library qualification

The driver is `test/library_upstream_spec.lua`. It performs three checks.

1. It resolves the vendored descriptors for `option`, `result`, `numbers`,
   `word` and `words`, including the `word -> numbers ->` and
   `words -> word` dependency edges.
2. It runs the pinned shen-jit v0.20 executable against the upstream tests.
3. It invokes the real shen-lua source loader and records the current
   non-foundation blockers instead of hiding them.

Run used for this evidence:

```text
SHEN_KL_DIR=klambda/43.7 luajit test/library_upstream_spec.lua
upstream foundation libraries: oracle and source-loader evidence passed
```

The oracle commands and results were:

```text
tests/result.shen                 11 passed, 0 failed
tests/result_typed.shen            4 passed, 0 failed
tests/option_typed.shen            3 passed, 0 failed
tests/typed.shen                 185 passed, 0 failed (typed)
```

The real source-loading driver currently reports 16/18 modules loaded. All
five foundation modules in this qualification load successfully:

```text
option, result, numbers, word, words
```

The remaining two failures are outside this test's scope and remain visible:

```text
bytes: fn: shen-jit.lower.builder is undefined
json: attempt to apply a non-function
```

The first is the missing native/assembler builder ABI needed by the bytes
module. The second is a JSON dependency or constructor gap. This evidence
does not claim either module is qualified.
