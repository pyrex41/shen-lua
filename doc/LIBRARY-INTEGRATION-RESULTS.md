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

## Upstream client runner

Use a separate process per client with SHEN_FASL=off and a verified 43.9
SHEN_KL_DIR. Run `luajit scripts/check-upstream.lua NAME`. The script checks
upstream counters and exits nonzero for any failure. Unmodified fixtures
remain available even where an optional capability is deferred.

| NAME | Local outcome | Notes |
|---|---|---|
| regex-portable | 110/110 | Explicitly omits section 9, the isolated worker test. Invalid hex now returns the Shen empty list. |
| regex | DEFERRED | Requires channels and isolates. |
| egraph | 46/49 | The egraph/smt helper loads. All three failures need a distinction between 2 and 2.0. |
| smt | 1051/1054 | Includes the upstream formula generator. Remaining cases concern 62-bit bounds. |
| codec | 30/31 | Pass the real v0.20 executable path as the next argument. A test-local binary read adapter replaces io/file. Image header passed. Declaration refusal failed on numeric bounds and literal kinds. |
| json | 84/89 | Precision and bounds. |
| prop | UNKNOWN | The 61-bit random draw exceeds the safe Lua number range. |
| grammar | UNKNOWN | Error while loading the grammar fixture. |

The portable profile runs all non-isolate regex tests with their original
assertions. It does not qualify the full isolate suite or the FFI binding.

## Additional fixture dependencies

The heap buffer client additionally needs cursor. The scripted I/O suite
loads tests/result_helpers.shen. All five supplemental files match the
same v0.20 revision and have individual SHA256SUMS entries. The portable
bytes suite keeps the typed helper and skips only the cross-isolate class
check. The portable buffer suite omits one inspection of Shen/JIT bytecode.
The complete buffer fixture remains runnable as buffer and fails that check.
All 117 scripted endpoint checks run without OS file or socket bindings.
