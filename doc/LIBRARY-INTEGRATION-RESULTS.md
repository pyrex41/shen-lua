# L1–L4 integration results

The real `.shenmod` sources were loaded through `library_loader`, the booted
`shen.lua` evaluator and the explicit registration adapter. This is a source
bound qualification run. The adapter currently makes only `option` load
successfully. `result` needs a `defstruct`/module adapter. The remaining
failures are recorded rather than hidden.

| Module | Result in shen-lua | First observed blocker |
|---|---|---|
| option | loaded with narrow namespace adapter | — |
| result | blocked | `fn: import is undefined`, then `defstruct` absent after envelope removal |
| numbers, word, words, bytes, buffer | blocked | `defun in expression position` in kernel compiler while reading shen-jit extension syntax |
| native | blocked | same extension syntax boundary |
| type-errors, markdown, prop, regex, io, grammar, json, egraph, codec, smt | blocked | upstream modules transitively require the unavailable extension/runtime surface |

The pinned shen-jit binary was used independently to run upstream fixtures.
`json` passed 89/89 and `regex` passed 111/111. The other fixture attempts
reported concrete missing module or helper names, including `cursor.new`,
`png-chunk.parse`, `egraph.verify-rule`, `prop.smt-models`, `smt-proof.shen`
and `te.dir`. Grammar also assumes its test working directory. These are
integration inputs for future adapters and are not represented as passing
shen-lua qualification.

L5 remains deferred. Datalog requires the isolate-backed `parallel` runtime.
