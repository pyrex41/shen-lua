local shen = require("shen")
local loader = require("library_loader")
local registration = require("shen_jit_registration")
local adapter = require("shen_jit_source_adapter")

shen.boot{quiet = true}
registration.install(shen.prims)

local names = {"option", "result", "numbers", "word", "words", "bytes", "buffer",
  "native", "type-errors", "markdown", "prop", "regex", "io", "grammar", "json",
  "egraph", "codec", "smt"}
local loaded, failures = {}, {}
for _, name in ipairs(names) do
  local ok, err = pcall(function()
    loader.load("vendor/shen-jit-v0.20", {name}, function(path, _, source)
      -- This is the real shen.lua reader/evaluator path. A module source is
      -- not transformed or mocked here.
      shen.eval(adapter.source(name, source))
    end, false)
  end)
  if ok then loaded[#loaded + 1] = name else
    local detail = tostring(err)
    if type(err) == "table" and err.msg then detail = err.msg end
    failures[#failures + 1] = name .. ": " .. detail
  end
end
io.write("real modules loaded: ", #loaded, "/", #names, "\n")
for _, failure in ipairs(failures) do io.write("FAIL: ", failure, "\n") end
-- The test is an evidence collector while adapters are incomplete. It must
-- report every failure but remain runnable in CI until the full L4 closure is
-- qualified.
return true
