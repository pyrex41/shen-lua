# Library loader API

`library_loader.lua` is the L1 boundary between `.shenmod` metadata and the
host Shen evaluator. It has no dependency on shen-jit.

```lua
local loader = require "library_loader"
local descriptors = loader.resolve("lib", {"json"})
loader.load("lib", {"json"}, function(path, descriptor, source)
  -- pass source to shen.lua's load/eval entry point
end, false) -- false selects tc- sources; true selects tc+ sources
```

`parse` validates descriptor version 1 and returns `name`, `requires`,
`typed`, and source records with `path` and `mode`. `resolve` returns a
dependency-first ordering and rejects cycles. `load` leaves evaluation to the
callback, so the runtime can use Shen's normal loader, a compiled FASL path or
a test double. The callback receives the descriptor, allowing feature checks
and provenance recording at the integration boundary.
