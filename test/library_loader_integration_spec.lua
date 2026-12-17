local loader = require("library_loader")
local shen = require("shen")

shen.boot{quiet = true}
local root = "test/fixtures/library"
local loaded = loader.load(root, {"loader-demo"}, function(_, _, source)
  shen.eval(source)
end)
assert(#loaded == 1 and loaded[1].sources == 1)
assert(shen.call("library-loader-demo", 41) == 42)
local typed = loader.load(root, {"loader-demo"}, function(_, _, source)
  shen.eval(source)
end, true)
assert(typed[1].sources == 2)
assert(shen.call("library-loader-demo-typed", 41) == 42)
return true
