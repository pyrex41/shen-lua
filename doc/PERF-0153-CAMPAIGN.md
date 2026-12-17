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
