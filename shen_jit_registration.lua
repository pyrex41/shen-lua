-- Install the Lua side of the shen-jit foundation into a booted shen-lua
-- primitive table. This adapter is intentionally explicit. Unknown names are
-- left unresolved so a real missing primitive produces a useful Shen error.
local C = require("port.shen_jit_compat")
local N = require("shen_jit_numbers")
local E = require("port.exact_fixnum")
local W = require("shen_jit_word")
local B = require("port.byte_scans")
local R = require("runtime")

local M = {}
local registered = setmetatable({}, {__mode = "k"})

local function install(P, name, fn, arity)
  P.F[name] = fn
  P.FA[fn] = arity
  registered[P] = registered[P] or {}
  registered[P][name] = arity
end

function M.install(P)
  for name, fn in pairs(require("port.fixnum_bits")) do
    local unary = name == "bit-not" or name == "bswap32" or name == "clz"
               or name == "ctz" or name == "popcount"
    install(P, "shen-jit." .. name, fn, unary and 1 or 2)
  end
  install(P, "shen-jit.integer-text", E.decimal, 1)
  install(P, "shen-jit.parse-integer", E.parse, 1)
  install(P, "shen-jit.decimal-float", function(text)
    assert(type(text) == "string" and text:match("^[+-]?%d+$"), "invalid decimal")
    local n = tonumber(text .. ".0")
    assert(n and math.abs(n) < math.huge, "decimal literal out of range")
    return P.F["shen-jit.float"](n)
  end, 1)
  local arities = {
    ["shen-jit.bytes?"] = 1, ["shen-jit.bytes"] = 1, ["shen-jit.bytes-length"] = 1,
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
  install(P, "shen-jit.fixnum?", function(x) return E.is_box(x) or (pcall(N.fixnum, x)) end, 1)
  install(P, "shen-jit.fixnum", N.fixnum, 1)
  install(P, "shen-jit.float", function(x)
    if E.is_box(x) then return W.to_float(E.to_word(x)) end
    return N.float(x)
  end, 1)
  install(P, "shen-jit.truncate", N.truncate, 1)
  install(P, "shen-jit.quotient", E.quotient, 2)
  install(P, "shen-jit.remainder", E.remainder, 2)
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
    if ok then return value end
    return default
  end, 3)
  install(P, "property", P.F["shen-jit.property"], 3)
  install(P, "sqrt", math.sqrt, 1)
  install(P, "truncate", N.truncate, 1)
  -- Pointers are an optional FFI representation. Portable byte buffers are
  -- tables or strings and deliberately do not masquerade as pointers.
  install(P, "shen-jit.pointer?", function(x) return false end, 1)
  install(P, "shen-jit.pointer-address", function(x)
    error("pointer-address: value is not a LuaJIT FFI pointer", 2)
  end, 1)
  install(P, "string->bytes", C.string_to_bytes, 1)
  install(P, "bytes-length", C.bytes_length, 1)
  install(P, "u8", C.u8, 2)
  local function tagged(x, tag)
    return P.F["absvector?"](x) and x[1] > 0 and x[2] == tag
  end
  install(P, "shen-jit.tagged?", tagged, 2)
  install(P, "shen-jit.struct-ref", function(x, i, size)
    assert(P.F["absvector?"](x) and x[1] >= size, "struct-ref: bad record")
    return P.F["<-address"](x, i)
  end, 3)
  install(P, "shen-jit.collect", function() collectgarbage("collect"); return true end, 0)
  local seals = require("port.library_sealing")(P)
  install(P, "sealed?", seals.is_sealed, 1)
  install(P, "seal", seals.seal, 1)
  install(P, "shen-jit.sealing", seals.sealing, 1)
  install(P, "shen-jit.seal", P.F.seal, 1)
  install(P, "shen-jit.sealed?", P.F["sealed?"], 1)
  install(P, "shen-jit.finally", function(work, cleanup)
    local ok, value = pcall(P.F.thaw, work)
    P.F.thaw(cleanup)
    if not ok then error(value, 0) end
    return value
  end, 2)
  install(P, "define-native", function(x) return x end, 1)
  install(P, "const", function(x) return x end, 1)
  -- `guard` is optimizer metadata in shen-jit. It has no portable runtime
  -- effect, so the source-form call returns its argument unchanged.
  install(P, "shen-jit.guard", function(x) return x end, 1)
  install(P, "guard", P.F["shen-jit.guard"], 1)
  install(P, "shen-jit.builder?", function() return true end, 0)
  local function constant(x)
    if type(x) == "number" or type(x) == "string" or x == R.NIL then return true end
    if R.is_cons(x) then return constant(x[1]) and constant(x[2]) end
    return false
  end
  install(P, "bytes.constant?", constant, 1)
  install(P, "bytes.class", B.class, 1)
  install(P, "bytes.class-not", B.class_not, 1)
  install(P, "bytes.find", B.find, 4)
  install(P, "bytes.span", B.span, 4)
  install(P, "bytes.span-back", B.span_back, 4)
  install(P, "bytes.lower!", B.lower_mut, 3)
  install(P, "bytes.lower", B.lower, 1)
  install(P, "bytes->string", B.to_string, 3)
  install(P, "bytes.hex", B.hex, 3)
  install(P, "bytes.unhex!", function(to, i, bytes, start, stop)
    return B.unhex_mut(to, i, bytes, start, stop) or R.NIL
  end, 5)
  install(P, "bytes.decimal", B.decimal, 4)
  install(P, "before-save", function(x) return x end, 1)
  install(P, "shen-jit.unprepared", function(x) return x end, 1)
  install(P, "shen-jit.annotated", function(x) return x end, 1)
  install(P, "buffer.storage", function(x) return x end, 1)
  install(P, "word.t", function(x) return x end, 1)
  -- Box words as ordinary little-endian byte buffers at the Shen boundary.
  local function unbox(bytes, offset)
    return {C.u16(bytes, offset), C.u16(bytes, offset + 2),
            C.u16(bytes, offset + 4), C.u16(bytes, offset + 6)}
  end
  local function box(word)
    local bytes = C.bytes(8)
    for i = 1, 4 do C.u16_set(bytes, 2 * (i - 1), word[i]) end
    return bytes
  end
  local shifts = {wshl=true, wshr=true, wsar=true, wrotl=true, wrotr=true}
  install(P, "shen-jit.word-op", function(op, a, b)
    local name = type(op) == "table" and op.name or tostring(op)
    if name == "wget" then return box(unbox(a, b)) end
    if name == "wof" then return box(E.to_word(a)) end
    a = unbox(a, 0)
    if name == "wfixnum" then return E.from_word(a) end
    if name == "wfloat" then return W.to_float(a) end
    local f = ({wof = W.of, wfixnum = W.to_fixnum, wfloat = W.to_float,
      ["w+"] = W.add, ["w-"] = W.sub, ["w*"] = W.mul,
      wand = W.band, wor = W.bor, wxor = W.bxor, wshl = W.shl,
      wshr = W.shr, wsar = W.sar, wrotl = W.rotl, wrotr = W.rotr,
      ["w<"] = W.lt, ["w<="] = W.le, ["wu<"] = W.ult, ["wu<="] = W.ule})[name]
    assert(f, "unsupported word operation " .. name)
    if not shifts[name] then b = unbox(b, 0) end
    local result = f(a, b)
    if type(result) == "boolean" then return result end
    return box(result)
  end, 3)
  -- `fn` and namespace externals consult the kernel arity property rather
  -- than the Lua-side FA table. Refresh it after installing adapter names.
  local entries = {}
  for name, arity in pairs(registered[P] or {}) do
    local fn = P.F[name]
    if arity then
      entries[#entries + 1] = R.intern(name); entries[#entries + 1] = arity
    end
  end
  P.F["shen.initialise-arity-table"](R.from_table(entries))
  return P
end

return M
