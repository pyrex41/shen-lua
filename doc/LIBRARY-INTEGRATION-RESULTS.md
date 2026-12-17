# Library execution on 43.9

From the repository root set SHEN_KL_DIR to a verified 43.9 klambda
directory when the default checkout still carries 43.7. Run

```sh
shasum -a 256 -c vendor/shen-jit-v0.20/SHA256SUMS
SHEN_FASL=off luajit scripts/check-library-sources.lua
```

In a fresh process, require("shen_jit_libraries") returns a loader taking
a Lua array of module names. It installs namespace support and the upstream
module and struct definitions. Loading a module installs definitions and
macros into the current Shen environment. Sources are marked complete only
after successful evaluation. Use a fresh process after a failure.

All 18 descriptors initialize. The result fixture checks 11 assertions,
and the unmodified markdown fixture includes a 16 MiB join. These run on
shen-lua. Source evaluation switches tc mode per descriptor, but a full
checked-load pass and the typed upstream clients remain UNKNOWN.

## Adaptations and remaining failures

- The Shen reader expands bytes native definitions. The loader substitutes
  seven registered scans, evaluates ordinary forms and checks the names.
- Private count, find, trim and drop definitions temporarily shadow kernel
  exports. The library requires the 43.9 namespace extension.
- The Lua number boundary rejects fixnums beyond the exact safe range.
  The upstream 62-bit fixnum domain remains incomplete. Byte buffers hold
  boxed words. Numeric and pointer representation differ from native JIT.
- The zero-arity builder predicate permits local grammar compilation. JSON now
  passes 84 of 89 upstream assertions. The remaining five involve large integer
  bounds. Other upstream runs found regex error differences
  and channel requirements, prop overflow, missing egraph and codec helpers,
  and SMT precision and generator issues. No new exceptions are accepted.
  Source initialization alone does not qualify these libraries.
- The serial datalog path requires generated kernels and remains deferred.
  Parallel isolates are outside this port's scope.
