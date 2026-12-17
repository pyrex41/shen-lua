# P3 candidate measurements

The focused workload in `bench/p3_candidates.lua` measures two existing Lua
override candidates without changing their implementation:

- `shen.beta` on a closed lambda term, 100,000 calls per sample
- `read-from-string` on a nested list form, 10,000 calls per sample

Run three interleaved samples on each architecture:

```sh
for mode in default; do
  SHEN_JIT_TUNING=$mode luajit bench/p3_candidates.lua
done
```

The output is a baseline for a later compose-layer implementation. A
candidate needs a differential test against the current implementation before
it is moved into a layer.
