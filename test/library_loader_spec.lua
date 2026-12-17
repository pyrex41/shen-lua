local loader = require("library_loader")
local d = loader.parse([[(shen.module
  (version 1) (name demo) (requires option result)
  (typed) (sources tc- "demo.shen" tc+ "demo-typed.shen"))]])
assert(d.name == "demo" and d.typed and #d.requires == 2)
assert(d.sources[1].mode == "untyped" and d.sources[2].mode == "typed")
local ok = pcall(loader.parse, "(shen.module (version 2) (name bad))")
assert(not ok, "unsupported descriptor version must fail")
local root = "vendor/shen-jit-v0.20"
local names = {"numbers","buffer","bytes","native","word","words","option","result",
  "type-errors","markdown","prop","regex","io","grammar","json","egraph","codec","smt"}
local seen, modes = {}, {}
local modules = loader.load(root, names, function(path, d, text, check)
  assert(#text > 0)
  for _, dep in ipairs(d.requires) do assert(seen[dep]) end
  seen[d.name], modes[path] = true, check
end)
assert(#modules == 18 and modes[root.."/regex/run.shen"] and modes[root.."/regex/api.shen"] == false)
assert(not pcall(loader.read, root, "../option"))
assert(not pcall(loader.parse, "(shen.module (version 1) (name a) (name b))"))
print("library loader: all 18 module descriptors and source paths verified")

local nested = require("library_loader").read("vendor/shen-jit-v0.20", "egraph/smt")
assert(nested.root == "vendor/shen-jit-v0.20/egraph" and nested.sources[1].path == "smt.shen")
for _, bad in ipairs({"/root", "a//b", "a/", "../b"}) do
  assert(not pcall(require("library_loader").read, "vendor/shen-jit-v0.20", bad))
end
return true
