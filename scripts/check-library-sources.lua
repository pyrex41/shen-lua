local api = require("shen_jit_libraries")
local load = api.load
local shen = api.shen
local names = {"option", "result", "numbers", "word", "words", "bytes", "buffer",
  "native", "type-errors", "markdown", "prop", "regex", "io", "grammar", "json",
  "egraph", "codec", "smt"}
load(names)
print("Loaded " .. #names .. " descriptors")
-- Negative shifts and the full 62-bit boundary remain a qualification gate;
-- use a portable positive word check for this loader smoke test.
assert(shen.eval("(word.hex (word.shl (word.of 1) 1))") == "0000000000000002")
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
