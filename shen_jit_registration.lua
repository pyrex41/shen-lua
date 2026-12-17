-- Install the Lua side of the shen-jit foundation into a booted shen-lua
-- primitive table. This adapter is intentionally explicit. Unknown names are
-- left unresolved so a real missing primitive produces a useful Shen error.
local C = require("port.shen_jit_compat")
local N = require("shen_jit_numbers")
local W = require("shen_jit_word")

local M = {}

local function install(P, name, fn, arity)
  P.F[name] = fn
  P.FA[fn] = arity
end

function M.install(P)
  local arities = {
    ["shen-jit.bytes"] = 1, ["shen-jit.bytes-length"] = 1,
    ["shen-jit.u8"] = 2, ["shen-jit.u8!"] = 3,
    ["shen-jit.u16"] = 2, ["shen-jit.u16!"] = 3,
    ["shen-jit.u32"] = 2, ["shen-jit.u32!"] = 3,
    ["shen-jit.s32"] = 2, ["shen-jit.s32!"] = 3,
    ["shen-jit.f32"] = 2, ["shen-jit.f32!"] = 3,
    ["shen-jit.f64"] = 2, ["shen-jit.f64!"] = 3,
    ["shen-jit.string->bytes"] = 1, ["shen-jit.bytes->string"] = 3,
    ["shen-jit.same?"] = 2, ["shen-jit.dict-find"] = 2,
    ["shen-jit.pvar-offset"] = 1, ["shen-jit.copy-bytes"] = 5,
    ["shen-jit.xxh64"] = 5,
  }
  for name, fn in pairs(C.primitives()) do install(P, name, fn, arities[name]) end
  install(P, "shen-jit.fixnum?", function(x) return pcall(N.fixnum, x) end, 1)
  install(P, "shen-jit.fixnum", N.fixnum, 1)
  install(P, "shen-jit.float", N.float, 1)
  install(P, "shen-jit.truncate", N.truncate, 1)
  install(P, "shen-jit.quotient", N.quotient, 2)
  install(P, "shen-jit.remainder", N.remainder, 2)
  install(P, "shen-jit.word", W.of, 1)
  install(P, "shen-jit.word->number", W.to_fixnum, 1)
  install(P, "shen-jit.word-add", W.add, 2)
  install(P, "shen-jit.word-sub", W.sub, 2)
  install(P, "shen-jit.word-mul", W.mul, 2)
  install(P, "shen-jit.word-and", W.band, 2)
  install(P, "shen-jit.word-or", W.bor, 2)
  install(P, "shen-jit.word-xor", W.bxor, 2)
  install(P, "shen-jit.word-not", W.bnot, 1)
  install(P, "shen-jit.word-shift-left", W.shl, 2)
  install(P, "shen-jit.word-shift-right", W.shr, 2)
  return P
end

return M
