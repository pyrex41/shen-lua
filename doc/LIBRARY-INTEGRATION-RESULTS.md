# L1–L4 integration results

The real `.shenmod` sources were loaded through `library_loader`, the booted
43.9 `shen.lua` evaluator and the explicit registration adapter. The
43.9 `extension-namespaces.kl` is loaded and initialized with `P.eval`/the
kernel loader. The upstream `src/port/module.shen` and `struct.shen` are then
loaded and initialized. This made both `option` and `result` load successfully,
with the remaining failures recorded rather than hidden.

| Module | Result in shen-lua | First observed blocker |
|---|---|---|
| option, result | loaded with native namespace extension and vendored module/struct support | — |
| native, type-errors | loaded | — |
| numbers, word, words, buffer, markdown, prop, regex, io, grammar, json, egraph, codec, smt | blocked | `fl+ is not a legitimate function name` from the shen-jit external-function ABI. The source explicitly maps `systemf` over `fl+`, `fx+` and related names, while Shen 43.9's `record-and-evaluate` rejects those generated external definitions. Registration and `shen.sysfunc? fl+` both succeed, so this is a source-form validation boundary rather than a missing Lua function. |
| bytes | blocked | `fn: shen-jit.lower.builder is undefined` |

The `bytes` blocker is intentional. `define-native` requires shen-jit's
`lower.builder` compiler service. The portable path is to add a composed
source layer whose byte operations call registered Lua helpers. No fake
lowering implementation is installed in this qualification run.

The pinned shen-jit binary was used independently to run upstream fixtures.
`json` passed 89/89 and `regex` passed 111/111. The other fixture attempts
reported concrete missing module or helper names, including `cursor.new`,
`png-chunk.parse`, `egraph.verify-rule`, `prop.smt-models`, `smt-proof.shen`
and `te.dir`. Grammar also assumes its test working directory. These are
integration inputs for future adapters and are not represented as passing
shen-lua qualification.

L5 remains deferred. Datalog requires the isolate-backed `parallel` runtime.
