# P3 walk experiment

Only the benchmark process installs the two generated definitions. Both
helpers retain the existing KL implementation for lists over 32 elements,
improper lists and replacement map functions. Beta also delegates binding
forms. The macro helper preserves handler precedence. The experiment
checks value and callback order, then times substitution followed by
a macro walk on a nested expression. Each sample runs 10000 iterations.

Run tools/compose-walk.sh check, luajit bench/compose_walk.lua and
luajit -joff bench/compose_walk.lua. Both generators must match the checked
artifact. Five local arm64 interleaved process CPU samples on 2026-12-17
gave the following seconds. The host was shared.

| Mode | KL minimum | KL median | Layer minimum | Layer median |
|---|---|---|---|---|
| JIT | 0.065791 | 0.070251 | 0.025989 | 0.028534 |
| Interpreter | 0.090067 | 0.091699 | 0.052067 | 0.054592 |

This is a microbenchmark. Whole-program speed, control effects, deep
recursion, live redefinition during callbacks and cross-architecture
regression safety remain UNKNOWN. Keep the layer out of normal boot.
