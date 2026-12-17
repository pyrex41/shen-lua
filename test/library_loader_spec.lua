local loader = require("library_loader")
local d = loader.parse([[(shen.module
  (version 1) (name demo) (requires option result)
  (typed) (sources tc- "demo.shen" tc+ "demo-typed.shen"))]])
assert(d.name == "demo" and d.typed and #d.requires == 2)
assert(d.sources[1].mode == "untyped" and d.sources[2].mode == "typed")
local ok = pcall(loader.parse, "(shen.module (version 2) (name bad))")
assert(not ok, "unsupported descriptor version must fail")
return true
