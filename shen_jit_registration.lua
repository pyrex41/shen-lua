-- Install the Lua side of the shen-jit foundation into a booted shen-lua
-- primitive table. This adapter is intentionally explicit. Unknown names are
-- left unresolved so a real missing primitive produces a useful Shen error.
local C = require("port.shen_jit_compat")
local N = require("shen_jit_numbers")
local W = require("shen_jit_word")
local R = require("runtime")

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
  -- Namespace/struct support asks for a property lookup before it can expand
  -- defstruct. Reuse the kernel's property vector and preserve the default
  -- on a missing property, matching shen-jit's primitive contract.
  install(P, "shen-jit.property", function(key, prop, default)
    local pv = P.GLOBALS["*property-vector*"]
    local ok, value = pcall(P.F["get"], key, prop, pv)
    return ok and value or default
  end, 3)
  install(P, "property", P.F["shen-jit.property"], 3)
  install(P, "sqrt", math.sqrt, 1)
  install(P, "truncate", N.truncate, 1)
  local function numeric(op)
    return function(a, b)
      if op == "<" then return a < b elseif op == ">" then return a > b
      elseif op == "<=" then return a <= b elseif op == ">=" then return a >= b
      elseif op == "/" then return a / b elseif op == "quotient" then return N.quotient(a, b)
      elseif op == "remainder" then return N.remainder(a, b) end
      return ({["+"] = function() return a + b end, ["-"] = function() return a - b end,
        ["*"] = function() return a * b end})[op]()
    end
  end
  for _, prefix in ipairs({"fl", "fx"}) do
    for _, op in ipairs({"+", "-", "*", "/", "<", ">", "<=", ">="}) do
      install(P, prefix .. op, numeric(op), 2)
    end
  end
  install(P, "flsqrt", math.sqrt, 1)
  install(P, "fxquotient", N.quotient, 2)
  install(P, "fxremainder", N.remainder, 2)
  install(P, "buffer.storage", function(x) return x end, 1)
  install(P, "word.t", function(x) return x end, 1)
  install(P, "shen-jit.word-op", function(op, a, b)
    local name = type(op) == "table" and op.name or tostring(op)
    local f = ({wof = W.of, wfixnum = W.to_fixnum, wfloat = W.to_float,
      ["w+"] = W.add, ["w-"] = W.sub, ["w*"] = W.mul,
      wand = W.band, wor = W.bor, wxor = W.bxor, wshl = W.shl,
      wshr = W.shr, wsar = W.sar, wrotl = W.rotl, wrotr = W.rotr,
      ["w<"] = W.lt, ["w<="] = W.le, ["wu<"] = W.ult, ["wu<="] = W.ule})[name]
    assert(f, "unsupported word operation " .. name)
    return f(a, b)
  end, 3)
  -- `fn` and namespace externals consult the kernel arity property rather
  -- than the Lua-side FA table. Refresh it after installing adapter names.
  local entries = {}
  for name, fn in pairs(P.F) do
    local arity = P.FA[fn]
    if arity then
      entries[#entries + 1] = R.intern(name); entries[#entries + 1] = arity
      if P.F["systemf"] and not name:find("^shen%.") then pcall(P.F["systemf"], R.intern(name)) end
    end
  end
  P.F["shen.initialise-arity-table"](R.from_table(entries))
  return P
end

return M
