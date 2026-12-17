# Performance campaign from shen-lua 0.15.3

Start at 29e1280. Reproduce the 43.9 results on arm64. Isolate experiments in
separate worktrees and review changes before integration. Keep timings local
until independently reproduced on x86 and long-running workloads.

| Track | Goal | Dependency and acceptance |
|---|---|---|
| P0 | Prevent false native higher-order failures | Rebind THORN and check proof, preserve supported native paths |
| P1 | Specialize THORN using upstream PR 28 | Guard dynamic calls and retain the ordinary path on unknown forms |
| P2 | Cache exhausted failures per query | P1, identity and search context guards, unchanged proofs and inference counts |
| P3 | Reduce repeated thaw cost | Verify continuation reuse and nil/false semantics |
| P4 | Reduce list allocation | Test actual list operations and preserve sharing |
| P5 | Prepare an application at build time | Cold build, isolated reload, no source dependency, measured startup |
| P6 | Guard numeric workers | Bound arithmetic and verify redefinition and fallback |

Admission requires source-bound tests and independent review. Negative results
stay in the ledger. No inference or execution time from a failed proof counts.

## Local results, 2026-12-17

Darwin arm64, LuaJIT 2.1.1785763465, base 29e1280. Runtime at 7668c8a.
Benchmark drivers at 36881a5. The last rotation was slower across all modes
and is included. Times are THORN search CPU seconds, excluding setup.

| Variant | Rotation 1 | 2 | 3 | 4 | 5 | Median |
|---|---:|---:|---:|---:|---:|---:|
| Stock | 2.923 | 2.907 | 2.844 | 2.658 | 4.665 | 2.907 |
| P1 scan | 1.320 | 1.160 | 1.258 | 1.203 | 2.202 | 1.258 |
| P2 scan and cache | .255 | .233 | .216 | .230 | .379 | .233 |
| P3 fixed thaw | 2.804 | 2.682 | 2.737 | 2.797 | 4.817 | 2.797 |
| P0 rebound wrapper | 2.625 | 2.770 | 2.756 | 2.867 | 4.056 | 2.770 |

All 25 reported 5,088,693 logical inferences and matched the canonical proof.
See [the reproduction instructions](../bench/thorn/README.md). The final
post-search binding invalidation checks were also run separately in both
optimized modes. A cached run recorded 1,644 hits and 4,706,251 saved
inferences. P1/P2 stay benchmark-only. The result covers one pure database.
P0 (a23c99a, 4bdd5e4) conservatively routes reachable call/findall forms
through CPS. It may also catch symbols in data or statically known goals.
P3 (66176d6 through 1fe5e92) stays opt-in via SHEN_FIXED_THAW=1 given the
overlap. bench/thaw_compare.lua checks repeated capture use through arity 8.

P4 (76637fe, cc49bef, 1fe5e92) retains the existing implementation.
bench/list_arena.lua at 3,000 cells measured 13.92 microseconds bulk and
11.80 single. bench/nrev_regression.lua measured 151.72 microseconds for
100 elements. P6 (940c040, 1fe5e92) remains a hand-written feasibility
test in bench/numeric_worker_0153.lua. Guarded fib(20) took 55.8 versus
55.28 microseconds and sum(10000) 2.36 versus 6.72. Both guards respected
redefinition. These probes do not justify compiler changes.

### Prepared images

P5 (7668c8a, 53561a5) is opt-in. Build trusted, self-contained files in
dependency order with `luajit build/make-bundle.lua app.lua --image a.shen b.shen`.
Use `local s = require("app")` in a fresh matching LuaJIT process. The image
executes top-level code at build and replay, so avoid external side effects.
Nested loads are unsupported. Replayed bytes seed a distinct downstream
cache key to avoid collisions with a clean session. Rebuild for host changes.

`scripts/check-prepared-image.sh` passed typed cross-file replay after source
removal, JIT on/off, malformed input, nested load, custom kernel and type error
checks. A separate image containing THORN and the database reproduced the
proof from an empty directory. `python3 bench/prepared_startup.py` measured
20 alternating fresh processes per variant through a checked square call.
Bundle median 112.71 ms (94–163), prepared 77.58 ms (59–101). The 30 ms goal
remains unmet. These timings include process launch on a loaded host.

### Qualification

Fresh archives of 7668c8a ran make test, then make certify and make golden
with SHEN_TYPECHECK_NATIVE=require for the latter two. All 45 specs exited
successfully per lane. The new redefinition spec asserts outcomes but does
not emit a numeric count. Each lane passed all 27 goldens.

| Kernel | Counted port assertions | Certification | Native | Hook KL | Fallback |
|---|---:|---:|---:|---:|---:|
| 43.4 | 2757 | 154 | 190 | 0 | 0 |
| 43.7 | 2763 | 157 | 190 | 0 | 0 |
| 43.8 | 2764 | 159 | 190 | 4 | 0 |
| 43.9 | 2764 | 159 | 190 | 4 | 0 |
| 43.9 diagnostics and fixed thaw | 2764 | 159 | 190 | 4 | 0 |

Diagnostics enabled SHEN_JIT_LINES, SHEN_JIT_STRING_EQ and SHEN_FIXED_THAW.
Hook dispatch is distinct from fallback. Independent P0/P5 review confirmed
routing and replay state restoration. Script permissions were corrected.
Independent validation of the final PR 28 adapter, x86, sustained OpenResty,
CI and release qualification remain outstanding.
