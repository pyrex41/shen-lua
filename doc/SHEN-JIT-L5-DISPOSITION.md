# L5 disposition

`datalog` remains a stretch goal. Its v0.20 descriptor requires `native`,
`bytes` and `parallel`; `parallel` is backed by shen-jit isolates and is not
part of the L1–L4 snapshot. Loading it without an isolate implementation would
change scheduling and failure semantics, so no sequential substitute is
claimed in this campaign. The retained upstream benchmark and source are the
qualification input for a later sequential design.

C-binding modules (`socket`, `sqlite`, `curl`, `fs`, `process`, `mmap`,
`tree-sitter`, `git`, `clock`, `memory`, `bignum`, and `ffi`) are deferred.
Each needs an explicit LuaJIT FFI contract and platform qualification. They are
excluded from the vendored snapshot and must not become implicit runtime
dependencies.
