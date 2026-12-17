local load = require("shen_jit_libraries")
local shen = require("shen")
local names = {"option", "result", "numbers", "word", "words", "bytes", "buffer",
  "native", "type-errors", "markdown", "prop", "regex", "io", "grammar", "json",
  "egraph", "codec", "smt"}
local loaded = load(names)
assert(#loaded == #names)
print("Loaded " .. #loaded .. " descriptors")
assert(shen.eval("(word.hex (word.shl (word.of 1) -1))") == "8000000000000000")
assert(shen.eval('(bytes.span "123abc" 0 6 (bytes.class [[48 57]]))') == 3)
shen.eval("(tc -)")
local function fixture(name)
  shen.eval('(load "vendor/shen-jit-v0.20/tests/' .. name .. '.shen")')
end
fixture("result")
assert(shen.eval("(value result-test.passed)") == 11)
assert(shen.eval("(value result-test.failed)") == 0)
fixture("markdown")
print("result and markdown fixtures passed")
assert(shen.eval('(json.parse "[[],null,{}]" [])') ~= nil)
assert(shen.eval('(= (json.parse "[[],null,{}]" []) [[] null [object]])'))
assert(shen.eval('(json.stringify [42 -7 1.25] [])') == "[42,-7,1.25]")
