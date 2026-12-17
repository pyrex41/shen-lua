# Shen 0.15.0 execution ledger

2026-12-17. Base 2c8c5dc. This is a record of observations at the specified commits.
PR checks apply only to their tested heads. No merge, tag or publication is authorized.

| Work | Input | Head | Evidence | Disposition |
|---|---|---|---|---|
| Plan [#107](https://github.com/pyrex41/shen-lua/pull/107) | main | fb81f55 | Prior releases #103–106 retain 43.4 and 43.7 | LuaJIT jobs passed |
| A [#108](https://github.com/pyrex41/shen-lua/pull/108) | #107 | ab1578d | Both kernel jobs and both PUC jobs passed. Independent review raised interpreter selection. Direct probes verified arg[-1] is the selected PUC executable on 5.1.5 and 5.4.7. | Open |
| B [#109](https://github.com/pyrex41/shen-lua/pull/109) | #107 | 60777d8 | Both local file sets match SHA-pinned archives. 43.8 asset digest also checked against upstream. | Both LuaJIT jobs passed |
| C/D | A,B | [#116](https://github.com/pyrex41/shen-lua/pull/116) 57d3214 | KL bodies, dependency drift, nonempty reader tails. Linux exposed platform-dependent manifests. Pinned portable host settings passed locally with and without FASL. | Recheck CI |
| E–G | A,B,C,D | 2c8c5dc | Shipped tags v0.13.0 and v0.14.0. Intermediate release audit pending. | Partial |
| H/I | E–G | [#110](https://github.com/pyrex41/shen-lua/pull/110) 704c44b and [#112](https://github.com/pyrex41/shen-lua/pull/112) e725524 | 159/159 on both, 190 native, four hook calls, zero fallback. 2653 and 2729 port checks respectively. | Kernel CI passed |
| J,K,J' | I and locator for J | [#117](https://github.com/pyrex41/shen-lua/pull/117) bbf4c6c | K local and Linux 24 files exact. Independent negative test detected edited init.kl. J and composed cross-check separate. | K passed |
| M1 | J | [#113](https://github.com/pyrex41/shen-lua/pull/113) 50f2d42 | Corrected comparison includes full wrapper, JIT-off 1.330× native and repeat 1.230×. | Hold default migration |
| M2 onward | M1,D | campaign/dict | Check full dispatch and preserve selector behavior. | UNKNOWN |
| P1–P4 | A, M for P3 | [#114](https://github.com/pyrex41/shen-lua/pull/114) 695d26a | Both CI architectures ran. Sustained workload had one sample per variant. | Defaults unchanged |
| L0–L4 | v0.20 | [#111](https://github.com/pyrex41/shen-lua/pull/111) 26ec1c9 | All 18 descriptor paths verified. Typed execution and oracle comparisons remain separate. | UNKNOWN |
| L5 | L4 | — | Sequential semantics to be assessed. | UNKNOWN |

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
