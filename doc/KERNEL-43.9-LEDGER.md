# Shen 0.15.0 execution ledger

2026-12-17. Base 2c8c5dc. This is a record of observations at the specified commits.
PR checks apply only to their tested heads. No merge, tag or publication is authorized.

| Work | Input | Head | Evidence | Disposition |
|---|---|---|---|---|
| Plan [#107](https://github.com/pyrex41/shen-lua/pull/107) | main | fb81f55 | Prior releases #103–106 retain 43.4 and 43.7 | LuaJIT jobs passed |
| A [#108](https://github.com/pyrex41/shen-lua/pull/108) | #107 | ab1578d | Both kernel jobs and both PUC jobs passed. Independent review raised interpreter selection. Direct probes verified arg[-1] is the selected PUC executable on 5.1.5 and 5.4.7. | Open |
| B [#109](https://github.com/pyrex41/shen-lua/pull/109) | #107 | 60777d8 | Both local file sets match SHA-pinned archives. 43.8 asset digest also checked against upstream. | Both LuaJIT jobs passed |
| C/D | A,B | [#116](https://github.com/pyrex41/shen-lua/pull/116) 57d3214 | KL bodies, dependency drift, nonempty reader tails. Linux exposed platform-dependent manifests. Pinned portable host settings passed locally with and without FASL. | Both LuaJIT jobs passed |
| E–G | A,B,C,D | 2c8c5dc | Shipped tags v0.13.0 and v0.14.0. #119 d5effd9 tested 43.5 and 43.6 at 154/154 each. | Partial |
| H/I | E–G | [#110](https://github.com/pyrex41/shen-lua/pull/110) 704c44b and [#112](https://github.com/pyrex41/shen-lua/pull/112) e725524 | 159/159 on both, 190 native, four hook calls, zero fallback. 2653 and 2729 port checks respectively. | Kernel CI passed |
| J,K,J' | I and locator for J | [#117](https://github.com/pyrex41/shen-lua/pull/117) bbf4c6c | K local and Linux 24 files exact. Independent negative test detected edited init.kl. J and composed cross-check in #120 365aee4. Review identified bundle and rock packaging gaps. Bundle and SCM rock fixed, RC rock integration in #126. | K passed |
| M1 | J | [#113](https://github.com/pyrex41/shen-lua/pull/113) 50f2d42 | Corrected comparison includes full wrapper, JIT-off 1.330× native and repeat 1.230×. | Hold default migration |
| M2 onward | M1,D | #124 c9b7eb0 | Verified dual lowering and strict 159/159 on the opt-in dictionary path. Remaining families pending. | UNKNOWN |
| P1–P4 | A, M for P3 | [#114](https://github.com/pyrex41/shen-lua/pull/114) 695d26a | Both CI architectures ran. Sustained workload had one sample per variant. | Defaults unchanged |
| L0–L4 | v0.20 | [#111](https://github.com/pyrex41/shen-lua/pull/111) 26ec1c9 | All 18 descriptor paths verified. Typed execution and oracle comparisons remain separate. | UNKNOWN |
| L5 | L4 | — | Serial path requires generated kernel assembly and installation. See investigation below. | DEFERRED |

## Integration heads

| PR | Depends on | Head | Review and evidence |
|---|---|---|---|
| #115 | #112 | 3360e70 | 0.15.0 candidate. Hosted kernel jobs passed. No tag or publication. |
| #118 | #107 | campaign/evidence | This rolling ledger. |
| #120 | #112 | 365aee4 | Hosted composition and four selectors passed. Package review caught bundle and rock omissions. |
| #121 | #114 | df9f964 | P2 opt-in. Independent capture, recursion and error exercises passed. Cache separation added after review. P3 candidates measured only. |
| #122 | #120 | a9bb86b | Bifrost v1. Local review and generated source checks passed. Independent CLI tests include wrong marker and nonzero exit. |
| #123 | #111 and 43.9 | f37d8d0 | 18 descriptors initialize. Upstream result 11/11, markdown including 16 MiB join passed. JSON 84/89. Typed clients and L4 UNKNOWN. |
| #124 | #113, #120, D | c9b7eb0 | Replaced qualified helper aliases with explicit system functions. Both hosts regenerate all four dictionary wrappers identically. |
| #125 | #116, #115 | 2925db7 | Four custom selector checks passed. Included source positions after review found the file missing from the initial drift check. |
| #126 | #115, #120 | 169d9fa | 159/159, native 190, intentional KL 4, fallback 0. Port 2729/2729. Both SCM and release rocks include generated overrides. |
| #127 | #123 and #126 | 2d1daa5 | Checked load reports line 3 column 50, with preserved user hook and no fallback. Local off/on. |
| #128 | #121 and #126 | 2ca3e31 | Paired P1 and P2 on 43.9. Local TLA evidence below. Hosted qualification UNKNOWN. |

These integration heads include prerequisites for testing. Review overlapping
changes against the named parents before merging. The queue accumulated
best-effort coverage jobs. Cancellation requested only for superseded runs
50126707782, 50125025881, 50124273431, 50122673940 and 50127755747.
No current-head result is inferred from a superseded job.

## Reproduce the initial certification

Run in the #108 checkout with LUA set to each PUC interpreter or luajit.
For LuaJIT export SHEN_TYPECHECK_NATIVE=require and run make golden as well.

```sh
set -e
for version in 43.4 43.7; do
  export SHEN_KERNEL="$version"
  "$LUA" test/certify_spec.lua
  make certify LUA="$LUA"
  if [ "$LUA" = luajit ]; then make golden LUA="$LUA"; fi
done
```

On arm64 the runner passed 13 checks per combination. Certification passed
154/154 and 157/157 respectively. Strict golden comparison passed 27/27 on each.
On #109 run SHEN_KERNEL=43.4 make verify-kernel and repeat for 43.7.

## Release measurements

[Candidate #115](https://github.com/pyrex41/shen-lua/pull/115) at 3360e70
reports 43.9 and 0.15.0. All four kernel jobs passed. The independent review
verified all four archives, the standalone bundle and the Nix evaluation.
The review flagged strict counter ordering. At this head typecheck_native.lua
increments the attempt counter before fallback_notice (lines 793–794).

Local arm64 trials used bench/ab/run.py at 695d26a with BASE fb81f55 (runtime
unchanged from 2c8c5dc) and NEW 3360e70. Five interleaved rounds per workload.
All figures are seconds, minimum / median. The kernel workloads differ in test
count. Record the slower medians as release risks pending isolated repeats.

| Invocation | 43.7 | 43.9 |
|---|---:|---:|
| boot 5 | 0.0554 / 0.0578 | 0.0577 / 0.0614 |
| coldboot 5 | 0.3651 / 0.4034 | 0.3855 / 0.4454 |
| kernel 5 with FASL off and native required | 3.5551 / 3.9237 | 3.1479 / 4.3673 |
| bench.lua 5 with the same strict settings | 0.1016 / 0.1379 | 0.0979 / 0.1230 |

## Tuning experiment

[CI run 50122546947](https://github.com/pyrex41/shen-lua/actions/runs/50122546947)
tested merge commit ba635ad4099ecb1757125cbfed3a2a07c6875066 for #114.
These are 43.7 measurements. Keep hot tuning opt-in. Boot trace counts
exclude the separate timing runs.

| Machine | Cold median default / hot (3) | Warm median default / hot (5) | Sustained seconds (1) | Boot traces / aborts / flushes default → hot |
|---|---:|---:|---:|---|
| Linux arm64 | 0.6328 / 0.5557 | 0.0940 / 0.0901 | 23.2075 / 20.5813 | 152 / 24 / 0 → 52 / 8 / 0 |
| Linux x86-64 | 0.8303 / 0.6465 | 0.1122 / 0.1068 | 25.7073 / 21.8604 | 135 / 15 / 0 → 38 / 3 / 0 |

## Bifrost qualification on 43.9

On macOS arm64 with Bifrost 65ad6a49c74571db6ae5480f02316b038b977777,
candidate #115 3360e701da84b77c35a754b805a5e7646f9eaa4f and Shen/JIT
v0.20, both live version probes returned 43.9. Reproduce with

```sh
scripts/check-bifrost-439.sh /path/to/bifrost /path/to/candidate /absolute/path/to/shen-jit
```

Stock Bifrost pins Lua 2c8c5dc with 43.7 and 43.4. Its 43.9 selector
skips Lua, so the script adds that selector in a temporary adapter file.
The shared non-heavy profile excludes version cases for other kernels and
the optional namespace capability. Strict two-port qualification returned
67 passes, two existing divergences and zero failures. Lua wrote the hushed
file and rounded 2^53+1 down. JIT left it empty and kept the integer exact.
No exceptions added. The separate Unicode suite has five JIT mismatches
against Lua's codepoint expectations and two agreements. This comparison
does not qualify the heavy workloads or an upstream adapter update.

## L5 investigation

At 8591b58 the L4 vendor set lacks datalog. Inspection of the v0.20
serial path found generated kernel assembly, installation and lookup in
addition to byte storage, struct and word operations. An ordinary serial
fixed point does not require channel emulation, but stubbing native code
generation would invalidate it. Serial execution remains DEFERRED pending
a verified implementation of those kernels. Parallel isolates remain out
of scope. Upstream-only test counts are excluded from port evidence.

## Bifrost update and performance replay

On 2026-12-17 the upstream Bifrost main ref reached
6e053013526473e9b81532785be2cdb35b1f984a. The new profile uses
`BIFROST=/path/to/bifrost tools/check-bifrost.sh` on #122. Review against
43.8, composition and live 43.9 check succeeded. A byte edit and a 43.7
runtime both produced status 1. The CLI now provides the composition
contract. The matrix still needs the temporary Lua selector extension.

The clean-tree matrix replay with #126 and this Bifrost revision gave the
same 67 passes and two recorded divergences. macOS arm64 Shen/JIT binary
SHA-256 was 8a4087a8bb490f456663ebc186c1f566dabe0a1e67e941ce2df9a90c55e507db.

On #128, local arm64, portable election states 3526 and 23634 respectively,
three interleaved rounds, median seconds. TLA_DIR pointed to lib/tla in
shencheck 42f8e24359fa28c9ce2b733eaa1ddb0cd5e1b06b. The checkout had unrelated
local files. These observations do not qualify x86 or establish speedups.

| Trial | c6 off / on | c7 off / on |
|---|---|---|
| P1 | 0.08298 / 0.07519 | 0.84271 / 0.69350 |
| P2 | 0.13725 / 0.09058 | 0.90433 / 0.70457 |

Set BASE and NEW to the same #128 checkout, SHEN_KERNEL=43.9, a fresh OUT
directory and PERF_NEW_JIT_TUNING=hot for P1. For P2 set that tuning to
default and PERF_BASE_TRAP_FACTORY=off and PERF_NEW_TRAP_FACTORY=on.
Run `python3 bench/ab/run.py tla 3`. An earlier single arm64 Urdr round
at 93262f4 on b5864d455320a13a218141443dc1db7e75e2f724 reported ALL PASS
with equal output digests on PRNG, search and world. Retain both opt-ins.

## Family and library replays on 2026-12-17

| PR | Parent | Head | Verification and disposition |
|---|---|---|---|
| #129 | #124 | bf6711c | M4 list and string opt-in. Combined replay below. |
| #130 | #124 | bb985d7 | M3 reader opt-in. Overlap found during integration review. |
| #131 | #123 | c4131fc | L2–4 nested descriptors and counter gates. Portable regex 110/110. Isolate section 9 DEFERRED. |
| #132 | #124 | bbf2f40 | M6 lambda-entry opt-in. Corrected system symbol registration. Dual generation and certification passed. |
| #133 | #124 | e369d52 | M5 Prolog opt-in. Removed text rewriting, guarded custom paths, embedded generated source. Dual generation and 159/159, 190 native, four hook, zero fallback. |
| #134 | #129 and #130 | f2a7d46 | Resolved boot, bundle, tests and lowering overlap. Combined dictionary, reader and list run 159/159, 190 native, four hook, zero fallback. |
| #135 | #124 | 3c41626 | M7 corrected input newline and dispatch assertion. Regenerated and certified 159/159, 190 native, four hook, zero fallback. Combined #127 replay pending. |
| #136 | #131 | bb4521a | JSON 89/89 and SMT 1054/1054, property 66/68. Python oracle 3000 comparisons each LuaJIT and PUC 5.4.7. Ordinary double reader unchanged in live boundary probe. |
| #137 | #136 | da29afb | Grammar 91/91 after avoiding gensym capture and implementing live definition sealing. Sealed replacement rejected, unseal retry succeeded. JSON 89/89, SMT 1054/1054, portable regex 110/110. |

Reproduce M5 with make check-generated then SHEN_KERNEL=43.9
SHEN_TYPECHECK_NATIVE=require SHEN_COMPOSE_PROLOG=on make certify.
For M7 omit the Prolog flag and run test/compose_typecheck_spec.lua with the
same kernel and native settings. Use the library-sources job in #137 for
the archive and SHEN_KL_DIR. Execute each scripts/check-upstream.lua client
in its own LuaJIT process with SHEN_FASL=off. The fixture reader adapts
decimal expression tokens. These results do not cover ordinary load or FASL.

Independent numeric review raised an overflow concern on word.to-fixnum.
The pinned word.shen routes this through wfixnum, which at bb4521a calls
E.from_word rather than W.to_fixnum. The multiplication high limbs are
nonnegative magnitude sums. Any nonzero value beyond limb four already
implies overflow. The independent arithmetic oracle includes both endpoints.
Out-of-range decimal literals intentionally fail, covered by the boundary probe.
Host-side metatable mutation and alternate definition paths require further review.

Bifrost HEAD was rechecked at 6e053013. The CLI passed review, compose
and check with #122. Hosted checks at 19:05 UTC still included queued jobs
on #121 onward and active coverage jobs on earlier heads. No defaults
are authorized by these observations. Whole-stack qualification is UNKNOWN.

## Stock host and direct oracle, 2026-12-17

| PR | Parent | Head | Evidence |
|---|---|---|---|
| #138 | #137 | 90cc555 | Property 68/68, egraph 49/49 and codec 31/31 on the macOS v0.20 executable. Port suite 2597/2597. Compiler flag restoration passed on exception. |
| #139 | #138 | dd9ef97 | Scripted I/O 117/117, portable bytes 1640/1640, portable buffer 99/99. Bytecode introspection remains unsupported, full buffer 99/100. |
| #140 | #139, #127, #126 | bc7c734 | Staged on stock 169d9fa. Location 3:50, two hook calls, zero fallback with FASL off/on/on. |
| #141 | #134, #133, #132, #135 | d05369b | Both generators and list checks passed. All families opt-in together, strict 159/159, native 190, hooks 4, fallback 0. |
| #142 | #140 | fdd62e3 | 43/43 scalar comparisons with pinned v0.20 wrapper on the 43.9 candidate. Covers shift masks, signed/unsigned comparison, overflow, mutation, copying, slicing, equality, identity and the eight bytes of one XXH64 digest. |

Independent compiler review raised signed zero. Both LuaJIT and PUC 5.4.7
returned zero with a negative infinite reciprocal for -1/math.huge.
The direct v0.20 comparison also matched. The independent RNG concern
was checked on a live full-range draw yielding 1306402047400102808. Integer
boxes now hide the metatable. The source literal policy at #136 was revised
after direct oracle comparison exposed one mismatch in 39 probes. Upstream
reads the minimum decimal literal as a float. Computing the minimum via
subtraction gives a fixnum. Both paths are tested in #142. The exact parser
and JSON retain the full signed range.

Local integration a50c710 staged the #139 library changes and #127
diagnostics onto #126. An invalid run with FASL disabled and native
required across every test failed 12 checks involving caches and custom
fallback. Rerunning SHEN_KERNEL=43.9 make test under normal settings passed
2749 checks across 49 specs. A separate native-required make certify passed
159/159 with 190 native, four hooks and zero fallback. The stock host
replayed JSON 89, grammar 91, egraph 49, io 117, portable bytes 1640,
portable regex 110, codec 31, portable buffer 99, prop 68 and SMT 1054,
all with zero reported failures. For codec pass the pinned macOS arm64
v0.20 executable as the second argument to scripts/check-upstream.lua.
The test supplies a scoped binary file read. No OS binding is claimed.
#140 makes the host staging reproducible without adding the optional
libraries to the release. The full a50c710 suite predates #142.

Hosted checks at 19:19 UTC had 46 successes, 14 running, 109 queued.
The 43.9 performance jobs on #128 were pending. CI, default migration,
cross-architecture performance acceptance and final review remain UNKNOWN.

## Combined source guard and client replay

#143 cfe2bf8 replays #126 and #125 on #141. All four selectors passed
460 override checks apiece. Custom source checks passed 6/5/4/4 in
descending version order, including explicit optional paths on a modified
43.9 tree. The combined opt-in workflow passed strict 159/159 with 190
native, four hook calls and zero fallback. No KNOWN entries changed.

#142 fdd62e3 repeated all ten client suites listed above on the separate
43.9 archive with the same pass counts. The workflow follow-up uses
scripts/stage-439-clients.sh to resolve the adjacent compiler changes in
isolated copies of #126 and #143. Both staged compilers matched their
locally tested counterparts byte for byte. On #143 with every family on,
the 43 probes matched. All 18 requested module descriptors initialized,
the result and markdown checks passed, and FASL off/on/on each reported
3:50 [51,52), two hook calls and no fallback. The workflow records the
exact flags. Staging does not change either release checkout.

At 19:23 UTC the upstream Bifrost HEAD was still 6e053013. GitHub showed
run 50119520844 in make coverage since 17:54 UTC and performance run
50130023452 queued. No coverage job on a current head was cancelled.

The combined CI follow-up on #142 is e52af65.

## Review disposition and P3

Independent review of cfe2bf8 reported no guard regression and verified
the 460 fingerprint and six custom-tree checks on 43.9. A compatibility
review raised a loader API mismatch. Reproducing on e52af65 returned a
function from require("shen_jit_libraries"), two descriptors for word and
8000000000000000 for a left shift of one by minus one. The direct oracle
also confirmed masked shift semantics. The reported table API was not
present at the reviewed head. The fixture totals are pinned runtime counts,
not counts of textual calls. SHA256SUMS binds the input files in CI.

#144 350336b depends on #143. Both lowerers matched walk.kl and the full
generated-source gate passed. Twelve differential forms passed with JIT
enabled and disabled. The five-pair local arm64 KL and composed medians
were 0.070251 and 0.028534 seconds with JIT, 0.091699 and 0.054592 without.
See doc/P3-WALK.md on that branch. The experiment stays bench-only.
Other P3 candidates, general closure changes beyond the trap trial, the
two-architecture sustained gates and default removal of native installers
remain open. No macrobenchmark acceptance is inferred.

Superseded runs 50126681558, 50130271980, 50134594252 and 50136782696
were confirmed cancelled. At 19:25 UTC #128 was still pending on both
architectures. No approval, merge, release or tag is recorded.
