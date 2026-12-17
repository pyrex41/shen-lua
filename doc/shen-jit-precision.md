# shen-jit 0.20 precision boundary

The portable word adapter stores all 64-bit values as four 16-bit limbs. Word
arithmetic, shifts, comparisons, and hashing therefore remain exact. The
conversion at `word.to-fixnum` is intentionally narrower: LuaJIT represents
ordinary Shen numbers as IEEE-754 doubles, whose exact signed-integer range is
`[-2^53+1, 2^53-1]`.

shen-jit 0.20's `prop.rng-nat` masks a word to 61 bits and then calls
`word.to-fixnum`; `prop.fixnum-range` and `smt` also use the signed 62-bit
boundaries. Returning a Lua number for those values would silently round them,
changing generator results and invalidating equality, ordering, shrinking, and
SMT constraints. Returning a word table would instead violate Shen's `integer?`
and arithmetic contracts. Consequently this campaign does not add a lossy
fallback or widen ordinary Shen numbers.

The executable boundary is in
`test/shen_jit_prop_precision_spec.lua`. With the actual 43.9 kernel and
library loader it verifies both exact word storage and the observable refusal
at the first 61-bit conversion:

```sh
SHEN_KL_DIR=../sl-i/klambda/43.9 \
  luajit test/shen_jit_prop_precision_spec.lua
```

The correct compatibility disposition is **DEFERRED** until a boxed exact
integer representation is designed for Shen arithmetic and type predicates.
That change is deliberately outside this scoped campaign; standard numeric
semantics remain unchanged.
