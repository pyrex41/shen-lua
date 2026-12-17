# L1–L4 integration results

The real `.shenmod` sources were loaded through `library_loader`, the booted
43.9 `shen.lua` evaluator and the explicit registration adapter. The
43.9 `extension-namespaces.kl` is loaded and initialized with `P.eval`/the
kernel loader. The upstream `src/port/module.shen` and `struct.shen` are then
loaded and initialized. This made both `option` and `result` load successfully,
with the remaining failures recorded rather than hidden.

| Module | Result in shen-lua | First observed blocker |
|---|---|---|
| option, result, numbers, word, words, buffer, native, type-errors, prop, io, egraph, codec, smt | loaded | 13/18 modules load with explicit registration, private `count`/`find` shadowing and kernel namespace support. Pointer predicates reject portable buffers and pointer-address rejects non-FFI values. `guard`, `builder?`, `unprepared` and related optimizer metadata are no-ops. |
| bytes | blocked | `fn: shen-jit.lower.builder is undefined` |
| markdown, json | blocked | portable byte scan receives a Shen buffer/view table where its current Lua oracle expects a byte index (`port/byte_scans.lua:28`) |
| regex | blocked | `fn: regex.bs-to-ranges is undefined` |
| grammar | blocked | `fn: grammar.members is undefined` |

The `bytes` blocker is intentional. `define-native` requires shen-jit's
`lower.builder` compiler service. The portable path is to add a composed
source layer whose byte operations call registered Lua helpers. No fake
lowering implementation is installed in this qualification run. The
integration test deduplicates source evaluation and exits nonzero whenever any
module remains blocked.

The pinned shen-jit binary was used independently to run upstream fixtures.
`json` passed 89/89 and `regex` passed 111/111. The other fixture attempts
reported concrete missing module or helper names, including `cursor.new`,
`png-chunk.parse`, `egraph.verify-rule`, `prop.smt-models`, `smt-proof.shen`
and `te.dir`. Grammar also assumes its test working directory. These are
integration inputs for future adapters and are not represented as passing
shen-lua qualification.

L5 remains deferred. Datalog requires the isolate-backed `parallel` runtime.
