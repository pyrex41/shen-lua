# L1–L4 integration results

The real `.shenmod` sources were loaded through `library_loader`, the booted
43.9 `shen.lua` evaluator and the explicit registration adapter. The
43.9 `extension-namespaces.kl` is loaded and initialized with `P.eval`/the
kernel loader. The upstream `src/port/module.shen` and `struct.shen` are then
loaded and initialized. This made both `option` and `result` load successfully,
with the remaining failures recorded rather than hidden.

| Module | Result in shen-lua | First observed blocker |
|---|---|---|
| option, result, numbers, word, native, type-errors, codec, smt | loaded | The adapter publishes only explicitly registered primitives and the kernel arity table. Source-defined `fl+`/`fx+` functions are left to `numbers.shen`. |
| words | blocked | `count is not a legitimate function name` |
| bytes | blocked | `fn: shen-jit.lower.builder is undefined` |
| buffer, markdown | blocked | `shen-jit does not export pointer?` |
| prop | blocked | `shen-jit does not export guard` |
| regex | blocked | `unknown struct type: buffer.builder` |
| io | blocked | `shen-jit does not export pointer-address` |
| grammar | blocked | `unknown struct type: io.error` |
| json | blocked | `unknown struct type: io.reader` |
| egraph | blocked | `find is not a legitimate function name` |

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
