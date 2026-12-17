# Shen 0.15.0 execution ledger

2026-12-17. Base 2c8c5dc. This is a record of observations at the specified commits.
PR checks apply only to their tested heads. No merge, tag or publication is authorized.

| Work | Input | Head | Evidence | Disposition |
|---|---|---|---|---|
| Plan [#107](https://github.com/pyrex41/shen-lua/pull/107) | main | fb81f55 | Prior releases #103–106 retain 43.4 and 43.7 | LuaJIT jobs passed |
| A [#108](https://github.com/pyrex41/shen-lua/pull/108) | #107 | ab1578d | Both kernel jobs and both PUC jobs passed. Independent review raised interpreter selection. Direct probes verified arg[-1] is the selected PUC executable on 5.1.5 and 5.4.7. | Open |
| B [#109](https://github.com/pyrex41/shen-lua/pull/109) | #107 | 60777d8 | Both local file sets match SHA-pinned archives. 43.8 asset digest also checked against upstream. | CI pending |
| C/D | A,B | e1ccdb9 | First pass checks registry metadata. Missing kernel body and dependency drift checks. | Revision required |
| E–G | A,B,C,D | 2c8c5dc | Shipped tags v0.13.0 and v0.14.0. Intermediate release audit pending. | Partial |
| H/I | E–G | campaign/kernel | Strict native and diagnostic routing require separate tests. | UNKNOWN |
| J,K,J' | I and locator for J | campaign/compose, campaign/selfhost | Require byte parity with pristine and composed builds separately. | UNKNOWN |
| M1 | J | 2ea0c6f | First benchmark increments a counter on only one side. No speed conclusion. | Revision required |
| M2 onward | M1,D | campaign/dict | Check full dispatch and preserve selector behavior. | UNKNOWN |
| P1–P4 | A, M for P3 | aaa9e22 | Early arm64 sample lacks sustained and x86 qualification. | Defaults unchanged |
| L0–L4 | v0.20 | 23e2626, 42fd3c5, 0477ebf | Parser, hash and oracle comparisons under review. | UNKNOWN |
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
