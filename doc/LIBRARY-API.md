# Library descriptor loader

The loader supports the version 1 fields used by the vendored 18 modules.
It parses the descriptor with the port's KL reader, resolves dependencies in
order and hands every source to a callback. Use only trusted library roots.

```lua
local loader = require "library_loader"
local modules = loader.resolve("vendor/shen-jit-v0.20", {"json"})
loader.load("vendor/shen-jit-v0.20", {"json"}, function(path, descriptor, source, check)
  -- The evaluator must apply the check flag and restore the caller's tc mode.
end)
```

The fourth callback argument tracks tc+ and tc- in source order. Passing
false as the fourth argument to load disables checking while retaining every
source. The typed field is metadata. Sealing and execution of the full upstream
suite require runtime support outside this descriptor parser.

`eval_source` parses a source file into real Shen forms and accepts narrow
`skip(form)` and `rewrite(form)` hooks. The bytes port uses the rewrite hook to
remove only nested `define-native` bodies, whose implementations are supplied
by portable byte-scan helpers. Ordinary forms continue through the booted
kernel evaluator.

### Optional checked loading on the composed 43.9 host

In a fresh interpreter with the compatibility libraries available, use
`local result, err, location = require("type_locations").load(path)`.
On error the second result contains the original exception. The third is
the upstream locator's text when it classified and located a type failure.
A pre-existing user hook takes precedence. Ordinary boot and certification
do not load this diagnostic module. Loading is synchronous and changes the
global typechecker temporarily, so serialize calls into the interpreter.
The CI diagnostic job uses the 43.9 host from #126 and the L2 files from
this branch. A stock 43.7 checkout lacks the required failure-hook dispatch.
