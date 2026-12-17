# Plan: kernel 43.9, shen-compose, and lessons from shen-jit 0.20

Status: Approved campaign (2026-12-17). Historical study baseline: shen-lua `main @ 912596b`
(0.12.0, ShenOSKernel 43.2). Inputs: shen-jit v0.20 (`af39109`), shen-compose v0.4.0,
shen-sources `shen-43.9` (tarball sha256 `c1f15da1…f63d`, the same hash shen-jit pins).

The plan came from three SME reviews (Torvalds lens: build, provenance and upgrade; Norvig lens:
semantics, overrides and tests; Carmack lens: LuaJIT performance), reconciled below.
Evidence lives under `/private/tmp/claude-502/s/898704440291/scratchpad/`, which is ephemeral.
Copy anything a PR cites into the PR.

Execution starts at verified origin/main 2c8c5dc. PRs #103–106 already delivered 43.4 (0.13.0) and 43.7 (0.14.0). Retain both selectors. Verify A and E–G against current code and test intermediate releases in isolation. Preserve released versions. Prepare a separate successor release for 43.9. Findings and line numbers below describe 912596b.

Legend: **[ran]** = verified by running it; **[read]** = from reading code or diffs; not run.

## 1. Findings that shape the plan

| # | Finding | Basis |
|---|---|---|
| F0 | `make certify` cannot fail. `run-kernel-tests.lua:119-136` prints `kerneltests result: ok` and exits 0 regardless of results, because it reads the wrong counter names (`passed=0 failed=0`). CI (`ci.yml`) runs only `make certify`, so "154/154" is checked by a person reading the log. | [ran] |
| F1 | **Dictionary bucket index (43.5, upstream `2286b31`).** The kernel's `shen.dict-index` uses `hash(K, cap+1) - 1`, and out-of-range values go to bucket 0. The native `bucket_at` (`prims.lua:1913-1922`) uses `hash(K, cap)`, slot `h+5`. After the bump, native `get`/`put`/`unput`/`arity` and the kernel's dict functions would use different buckets for the same key, with no error. | [read]; the formula mismatch was confirmed against the 43.9 `dict.shen` |
| F2 | **Signatures bypass `declare` (43.3/43.4).** 43.9 `stlib.kl` contains no `(declare ` calls and registers every signature through `shen.declare-with-signature`, as do the features, pattern-matching and expand-dynamic initialisers. These sites hook only `declare`: `typecheck_native.lua:710-718` (NativeSig), `boot.lua:1179` (fasl), `boot.lua:1517-1530` (stlib signature cache) and `boot.lua:538/611/628` (replay). A missing NativeSig answers `false` (`typecheck_native.lua:458`), so typed calls to stdlib functions would become silent type errors. | [ran] the grep of 43.9 stlib.kl; [read] the consequence |
| F3 | **Type-failure hook (43.8).** The t-star drivers call `shen.watch`, `shen.expression-failed` and `shen.rule-failed`, which the native translator rejects ("cannot translate driver `shen.watch`"). On unmodified 43.9 KL, the default mode passes 159/159 only because it falls back to the slower KL typechecker for the whole process. Under `SHEN_TYPECHECK_NATIVE=require`, 22 tests fail and the exit status is still 0 (F0). Also, `shen.watch-again` resets `shen.*infs*` behind the native inference counter. | [ran] |
| F4 | **shen-lua can rebuild the kernel's KLambda.** `(load "make.shen") (make)` on the 43.9 tarball runs in about 2 s. With gensym digits normalised, 22 of 23 files match upstream. Two defects block using shen-lua as a KL compiler. (a) **Non-portable output**: `extension-type-annotations.kl` contains `(shen.lua-run-query1 "shen.lua-query7913" …)`, which the native Prolog compiler (`prolog_compile.lua:1234`) leaks into emitted KL. `SHEN_PROLOG_NATIVE=off` removes it. (b) **Gensym drift**: `yacc`, `core` and `declarations` are byte-identical, and then `load.kl` starts 2 gensyms ahead (V1264 vs V1262), reaching about +20 by `dict.kl`. The drift persists with `SHEN_FASL=off SHEN_PROLOG_NATIVE=off SHEN_TYPECHECK_NATIVE=off`. **Cause UNKNOWN**: either a 43.2 host kernel building 43.9 sources, or a native override that consumes gensyms differently. | [ran] `scratchpad/selfhost/` |
| F5 | **JIT behaviour (arm64, M5).** In the suite with FASL off: 23,401 traces, 24,870 aborts and 11 full mcode flushes. 22% of the time is spent in the JIT compiler, and `-joff` is only about 1.25× slower. Top abort reasons are NYI `UCLO`/`FNEW` (closures created inside defun bodies; 158 of 1,201 kernel protos have UCLO) and a blacklisted `cons` (`runtime.lua:41`). Setting `hotloop=500, hotexit=100` gave 4,661 traces, 0 flushes, FASL-off median about −10% and warm suite −9%; fib was neutral. `boot.lua:55` overrides any `-O` passed on argv. | [ran] arm64 only; `carmack/EVIDENCE.txt` |
| F6 | Already fine: the kernel and fasl caches hash every `.kl` plus `prims.lua` (`boot.lua:287-300, 845-851`). The 43.9 `read-loop` change is a free O(n²)→O(n) win, since no override touches it. The 43.4 one-pass let/do macro expansion is also free. | [read] |

## 2. Where the SMEs disagreed, and the resolution

- **Staged vs single bump: staged.** Release tarballs exist for 43.3–43.8. Each import commit carries only the vendored bytes plus the Lua fix it requires (F1 in particular), so every kernel tag is a clean bisect point. H's import and its translator fix must land in one commit, so the native typechecker never silently falls back at any commit.
- **Compose "not now" vs "three small layers": adopt it with a real first layer.** The Torvalds objection is only to a toolchain with no inputs. The first layer is a real behaviour change that only a Shen-level edit expresses well: keep the checking file name across `load`/`input-h+`/`work-through` so type errors can report locations, as shen-jit 0.19 does. This needs the 43.8 source-positions extension, so compose follows I. `precompiled-function?` belongs to P3.
- **Who compiles composed Shen to KL: the pinned shen-jit 0.20 binary at first; shen-lua self-hosted once K is green.** F4 shows self-hosting is close: it is portable with `SHEN_PROLOG_NATIVE=off`, but not yet byte-identical. K must first find out whether the gensym drift comes from the host kernel version or from a native override. If it comes from the host version, K's gate can only pass once shen-lua itself runs 43.9, so K comes after I.
- **The signature hook moves; it is not duplicated.** Hook `shen.declare-with-signature` only. `declare` calls it, so wrapping both would record each signature twice in NativeSig and the fasl/boot replay.
- **Number reading / always-factorise (shen-jit semantics.md): do not follow.** Both are observable deviations from the kernel. Add numeric-literal cases to Bifrost first, since it has none today.
- **Overrides move into compose layers (owner decision, §5–6).** The SMEs' speed objection, that a Shen layer brings back the F-table round trip, is answered by having layers call `lua.*` primitives that are bound as direct calls (M1). `klambda/` stays byte-identical to upstream; nothing is ever generated into it.

## 3. PR DAG

```
A (verify failure exits) + B (archives) → C fingerprints + D differentials
A+B+C+D → audit E 43.4 → F 43.5 → G 43.6/7 → H 43.8 → I 43.9 release candidate
L0 inventory → L1 loader and foundation → L2 libraries and locator → L3 → L4 → L5 feasibility
I + L2 locator → J location layer (pinned jit) → M1 direct calls → M2…Mn families
I → K pristine self-host → J' (also requires J, recheck each M layer)
A → P4 profiling → P1 tuning and P2 closures
D + M1 + corresponding M family + P4 → P3 measured layers
```

**Track 1: gates (parallel, first)**
- **A. Make certification fail when tests fail.** Fix the counters and exit 1 on failure or error (`run-kernel-tests.lua`). Add a CI job with `SHEN_TYPECHECK_NATIVE=require`, plus a nightly Lua 5.1 and 5.4 certify. Record the baseline: it may expose failures that already exist on 43.2.
- **B. `make verify-kernel`.** `tools/kernel-deps.sh` fetches the tarball pinned by sha256 and byte-compares it with `klambda/` and `tests/`. Keep manifests outside klambda/ under tools/.
- **C. Fingerprint every native override,** not just the typecheck and Prolog ones. Cover all `install()` targets (`prims.lua:2253-2342`), `lambda-entry`, the Prolog prims, and the boot/typecheck wrappers of `declare`, `load` and `pr`, together with their kernel dependencies (`get` → `shen.dict->`, `shen.<-dict`, `shen.dict-index`, `hash`). Widen the generated-name normaliser (`typecheck_native.lua:221`). This is shen-lua's equivalent of `shen-compose --review-against`: on the 43.9 KL it must name F1 and F2.
- **D. Differential override spec** (`test/overrides_spec.lua`, after shen-jit `tests/overrides.shen`). Run each native override against its captured original over generated values: ±0, NaN, 2^53±1, variables, `bar!`, UTF-8, improper lists, vectors, tuples and closures. Compare values and value-vs-error, and check reader tail identity, which the source-positions extension relies on. Keep `KNOWN` and `LEFT_OUT` lists with reasons. Run under LuaJIT and Lua 5.4.

**Track 2: kernel import (sequential; each commit = vendored bytes + required fix)**
- **E. 43.4.** Move the hook to `shen.declare-with-signature` in NativeSig, fasl and boot replay. Measure the stdlib signature cache: precompiled signatures may make it pointless, in which case delete it in a follow-up commit; otherwise bump `SIGS_FORMAT`. Add an invariant that the `*sigf*` count equals the NativeSig count, falling back to the KL typechecker otherwise. Run upstream `tests/regressions/factoriser-cond.shen`.
- **F. 43.5.** Make `bucket_at` use dict-index semantics, in the same commit as the import. Add a spec: native put, then kernel `<-dict`/`dict-fold`, on a size-1 dict. Run `long-forms.shen`. Note the dict iteration order change in the CHANGELOG.
- **G. 43.6 + 43.7.** List patterns in custom patterns; `read-data`/`eval-data` become stdlib names, which is a compatibility note. Run the Bifrost check.
- **H. 43.8.** Either hand-port `shen.watch` and `shen.expression-failed`, or teach the translator "plain call then fail". Route `watch-again`'s infs reset through the native counter. When `shen.*type-failure-hook*` is not `false`, send the whole query to the KL typechecker, because the native engine materialises fresh conses and the hook compares terms by identity. Boot or vendor `extension-source-positions.kl`. Re-baseline the 431,741-inference invariant and the golden corpus. Gate: the 22 F3 failures pass under `require`.
- **I. 43.9 + successor release.** Record the composed-kernel lineage (pristine S43.1 + `modifications/`) in PROVENANCE. Fix the stale `*release* "0.1"` (`boot.lua:191`). Write a CHANGELOG compatibility section covering `(version)`, dict order, new globals and the hook. Add the rockspec. Benchmark against 0.14.0 and historical 0.12.0 with numbers bound to commit and command.

**Track 3: compose**
- **K. Self-hosted, byte-identical KL builds** (after I). Add a `SHEN_PURE_KL=1` mode that turns off the native Prolog compiler's KL emission (F4a). Bisect the gensym drift (F4b) starting at the first `load.kl` defun. Gate: running `make.shen` **and** `make-stlib.shen` (which builds `stlib.kl`) on shen-lua reproduces the tarball's `klambda/` byte for byte. Keep that check in CI afterwards; it tests the whole reader, macro and compiler pipeline.
- **J. Adopt shen-compose,** with type-error locations as the first layer. Composed Shen is compiled to KL with the pinned shen-jit binary until K is green (J'), then with shen-lua, keeping shen-jit as the cross-check.
  - Layout: `port/kernel/manifest.shen` and `port/kernel/*.shen`, written against `sources/` from the pinned tarball.
  - Generated output: `klambda-port/overrides.kl`, committed so LuaRocks users need no toolchain, and hashed in `generated.sha256`.
  - Make targets: `make compose`, `make check-generated` (CI; also `shen-compose --check`) and `make review-kernel OLD= NEW=` (wraps `--review-against`; its output is required in every future kernel-import PR).
  - Pin the shen-compose binary by sha256 per platform.
  - Optional Linux CI job: compile the same composed Shen with pinned shen-jit and require byte-identical KL.
  - Port shen-jit's `lib/type-errors.shen` locator; use L2’s seven operations below. J alone owns location integration. M preserves it.

**Track 4: performance (P3 follows M, each gated by A plus `-jv` counts plus interleaved min/median)**
- **P1. JIT hot counters.** Trial opt-in `hotloop=500, hotexit=100` in `boot.lua:55`, keeping the `SHEN_JIT_OPT=off` escape. Measured only on arm64 with load- and typecheck-heavy runs, so gate on x86 CI and steady-state workloads (urdr prng/world, tla c6/c7) before merging. Also investigate why mcode allocation fails despite `maxmcode=131072`.
- **P2. Get `UCLO`/`FNEW` out of traceable paths.** In `compiler.lua`, emit lambdas through chunk-level factories `KC[n](caps…)` sunk to the branch that uses them, and emit `trap-error` as `pcall(KC[k], caps…)` (`compiler.lua:2333`; 31 kernel sites). Targets: `shen.consumeN`, `shen.l-rules`, `source-macro-walk`, `beta`, and `PARTIAL` (`prims.lua:140`). This is about trace coverage, not closures-as-tables, which `PERF-HANDOFF` already rejected.
- **P3. Port measured shen-jit overrides as compose layers calling Lua helpers**, each with a D-style differential test: `shen.beta` and `shen.source-macro-walk` (direct walk of the first 32 children; these are also abort sites), `shen.insert-h`/make-string by offset, the remaining reader runs (`<sym>`, `<digits>`, `<shortnatters>`, the `<atom>` gate, and read-from-string by offset, bench-gated), `precompiled-function?` → true (43.4+; needs a redefinition test), `sysfunc?`/`internal?` set caches (only matters with namespaces/packages), and `remove`.
  - Not transferable, or already done: closure-free unification and prolog vector pooling (the soa32 engine covers them), map two-per-iteration, lazy lambda forms, `(thaw (freeze E))`, and the collector.
- **P4. Profiling hygiene.** Keep `@kernel/<file>` chunk names through `string.dump` so `jit.p` attributes correctly. Verify the `"sys":29` FNEW attribution before acting on it.
- **Measurement.** Extend `bench/ab` (interleaved, min/median) to write `perf-history/runs/<machine>/<series>/<commit>.json`, recording the commit, the LuaJIT version, `jit.opt`, the kernel version, samples, trace/abort/flush counts, bytes per inference and the inference count. Workloads: the suite (warm, FASL-off and cold), boot, the reference typecheck, Einstein, urdr, tla c6, read-from-string over the kernel sources, make-string ×1M, and a datalog load. Add a cross-check row for shen-jit 0.20 and shen-scheme at the same kernel version.

**Track 5.** Follow §7. Separately verify launcher multi-form eval and failure exits.

All performance changes require arm64 and x86, cold, warm and sustained runs, trace counts and interleaved measurements. Reject or keep opt-in pending evidence. Strict native mode must show zero fallback. Hook tests require explicit observable KL routing and verified file locations in a separate run.

## 4. Refusals (all three SMEs agree)
- Editing or generating into `klambda/`.
- One squashed 43.2→43.9 commit, or an import split from its required fix.
- Counting a step as green while the native typechecker has silently fallen back.
- Making shen-jit, shen-scheme or shen-compose an install-time or run-time dependency.
- Replacing the runtime fingerprint fallback with a build-time check only (`SHEN_KL_DIR` users run kernels CI never saw).
- Following shen-jit's deliberate semantic deviations without a Bifrost decision.

## 5. Owner decisions (2026-12-17)
1. **Compose scope: move the overrides into layers**, as shen-jit does. The track is defined below as M.
2. **shen-compose 0.4.0**, the latest and what shen-wasm uses, pinned by sha256 per platform.
3. **JIT tuning (P1) is part of this work.** It still has to pass the x86 and steady-state gate before merging.
4. **Libraries: approved through L4.** See §7.

## 6. Track M: overrides as compose layers (replaces J's narrow scope)

The pattern is shen-jit's. A layer edits the kernel *source*. Where speed matters, its body calls a **port primitive** (`lua.*`) implemented in Lua, for example `(override get ...)` with a body that calls `(lua.dict-get Dict Key)`. Layers say *which* kernel code changes and why; Lua keeps the fast inner loops. This addresses the speed objection, as long as the compiler binds `lua.*` primitives as direct upvalues rather than `F[...]` lookups, which is the same mechanism prims already uses.

- **M0** (after I): add `port/kernel/manifest.shen` with the layout from J. Composed output goes to `klambda-port/overrides.kl`, which is committed and hashed. It is compiled by pinned shen-jit until K is green, then by shen-lua.
- **M1**: register `lua.*` primitives in the compiler as direct calls. Gate: compare caller through composed wrapper to helper against current native dispatch with JIT on/off. Test higher-order calls, partial application, redefinition and FASL reload. Bind only registered names.
- **M2..Mn, one family per PR**, in this order: dict/property (`get`, `put`, `unput`, `arity`, `bucket_at`), reader (`<s-exprs>`, `<strcontents>`, `<alphanums>`, `<whitespaces>`, `cons-form`, read-from-string), list/string (`map`, `append`, `proc-nl`, `str->bytes`, `hash`), Prolog primitives (`deref`, `bindv`, `unwind`, `newpv`, `lzy=`), lambda-table (`lambda-entry`), and the loading/typecheck entry points (`input-h+`, `work-through`, `load`, which also carries the type-error-location feature). Each PR removes the matching `install()` entry from `prims.lua`, and D's differential spec must stay green with no new KNOWN entries.
- **Stays Lua, wired by layers**: the native typechecker engine (`typecheck_native.lua`) and the soa32 Prolog engine. A layer replaces the kernel's entry expression with a `lua.*` call; the machine translation of t-star drivers stays Lua.
- **Guards**: `make review-kernel` (`--review-against`) on every future kernel import. Keep the runtime fingerprint check for `SHEN_KL_DIR` users, so a composed override built against 43.9 is not loaded over a different kernel without a warning.
- **Gate per PR**: certify under `require`, `make test`, PUC 5.4, and bench (interleaved min/median) showing no regression beyond noise.

## 7. Library delivery

L0 generates descriptor and source closure at v0.20. The historical estimate of 46 foundation primitives is provisional. Track dynamic references explicitly.
L1 implements the loader, numbers, buffer, bytes, native, word, words, option and result. Differentially test precision boundaries, overflow, signed and unsigned shifts, byte indexing, mutation, slices, hashing and equality against upstream.
L2 adds markdown, prop, regex and type-errors. The locator uses same?, dict-find, pvar-offset, u8, bytes->string, string->bytes and bytes-length.
L3 adds io then grammar then json, which requires both.
L4 adds egraph, codec and smt.
L5 evaluates sequential datalog against upstream semantics. Defer C bindings and parallel isolates.

Record source hashes, revision, license, deviations, typed and untyped loading and upstream test results for each port. Keep compatibility modules separate. Preserve the historical survey below as estimates only.

| Tier | Modules (lines of Shen) | Extra beyond the foundation |
|---|---|---|
| Pure, foundation only | markdown 329, prop 748, smt 923, hyperloglog 600, cursor 116, floats 73, http (parser) 229 | none |
| Pure, +1–3 prims | regex 2181, egraph 687, layout 429, io 867, deadline 97, codec 1122, type-errors 685 | dict-find, same?, function, struct/module, pvar-offset |
| Needs more runtime | json 489, grammar 1289, refine 2317, datalog 5593 | module system, sealing, typecheck hooks; datalog also needs `parallel` (isolates; a sequential fallback is plausible) |
| FFI / C adapters | socket, sqlite, curl, fs, process, mmap, tree-sitter, git, clock, memory, bignum, ffi | LuaJIT FFI bindings, one by one; out of scope unless a need arises |

Note that `type-errors` is the locator J/M needs. shen-jit is BSD-3, so vendor with LICENSE and an `UPSTREAM.md` naming the revision, as shen-jit does for its own vendored code.
