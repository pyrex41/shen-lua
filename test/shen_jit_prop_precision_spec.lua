-- Source-bound evidence for the 62-bit shen-jit property generators.
-- Run with SHEN_KL_DIR pointing at the pristine 43.9 klambda tree.  This is
-- intentionally an expected-boundary test: no lossy conversion is permitted.
local W = require("shen_jit_word")
local loader = require("shen_jit_libraries")
local shen = require("shen")

loader({"option", "result", "numbers", "word", "words", "buffer", "native", "prop"})

-- The word limbs can represent the complete unsigned 64-bit domain exactly,
-- but a Shen fixnum is a LuaJIT double and cannot carry prop's 61-bit result.
local sixty_one = W.shr(W.bnot(W.of(0)), 3)
local ok, err = pcall(W.to_fixnum, sixty_one)
assert(not ok, "word.to-fixnum must reject an inexact 61-bit Lua number")
assert(tostring(err):find("2%^53%-1"), "overflow must identify the exact boundary")

-- Exercise the real upstream prop definition through shen.eval, rather than
-- an isolated Lua implementation or a synthetic replacement.
local ok2, err2 = pcall(function()
  return shen.eval("(prop.rng-nat (prop.rng-new 0) 2305843009213693951)")
end)
assert(not ok2, "prop.rng-nat must not silently round a 61-bit result")
assert(tostring(err2):find("word.to%-fixnum: overflow"),
       "prop boundary must remain observable")

print("shen_jit_prop_precision_spec: exact 64-bit words, explicit 61-bit boundary")
