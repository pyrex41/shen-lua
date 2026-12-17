-- Compatibility primitives used by the shen-jit library ports.
--
-- The module deliberately has no dependency on the Shen runtime. Compose
-- layers can bind these functions as lua.* primitives, while unit tests can
-- exercise the numeric and byte contracts directly on LuaJIT and PUC Lua.
local M = {}

local function integer(x, name)
  if type(x) ~= "number" or x ~= math.floor(x) then
    error(name .. ": expected an integer", 2)
  end
  return x
end

function M.fixnum(x)
  x = integer(x, "fixnum")
  -- Shen's portable fixnum range is the exact-integer range of a double.
  if x < -9007199254740991 or x > 9007199254740991 then
    error("fixnum: integer overflow", 2)
  end
  return x
end

function M.float(x)
  if type(x) ~= "number" then error("float: expected a number", 2) end
  return x + 0.0
end

function M.truncate(x)
  if type(x) ~= "number" then error("truncate: expected a number", 2) end
  if x ~= x or x == math.huge or x == -math.huge then
    error("truncate: non-finite number", 2)
  end
  return M.fixnum(x < 0 and math.ceil(x) or math.floor(x))
end

function M.quotient(a, b)
  a, b = integer(a, "quotient"), integer(b, "quotient")
  if b == 0 then error("quotient: division by zero", 2) end
  return M.fixnum((a < 0) ~= (b < 0) and math.ceil(a / b) or math.floor(a / b))
end

function M.remainder(a, b)
  a, b = integer(a, "remainder"), integer(b, "remainder")
  if b == 0 then error("remainder: division by zero", 2) end
  local q = M.quotient(a, b)
  return M.fixnum(a - q * b)
end

-- Mutable byte storage. Indexes are Shen-style zero-based offsets.
local Bytes = {}
Bytes.__index = Bytes

function M.bytes(n)
  n = integer(n, "bytes")
  if n < 0 then error("bytes: negative length", 2) end
  local t = setmetatable({ data = {}, length = n }, Bytes)
  for i = 0, n - 1 do t.data[i] = 0 end
  return t
end

function M.bytes_length(b)
  if getmetatable(b) ~= Bytes then error("bytes-length: expected byte storage", 2) end
  return b.length
end

local function slot(b, i, width)
  if getmetatable(b) ~= Bytes then error("byte access: expected byte storage", 3) end
  i = integer(i, "byte offset")
  if i < 0 or i + width > b.length then error("byte access: offset out of range", 3) end
  return b, i
end

function M.u8(b, i)
  b, i = slot(b, i, 1)
  return b.data[i]
end

function M.set_u8(b, i, v)
  b, i = slot(b, i, 1)
  v = integer(v, "u8")
  if v < 0 or v > 255 then error("u8: value out of range", 2) end
  b.data[i] = v
  return b
end

function M.u16(b, i)
  b, i = slot(b, i, 2)
  return b.data[i] + b.data[i + 1] * 256
end

function M.u32(b, i)
  b, i = slot(b, i, 4)
  return b.data[i] + b.data[i + 1] * 256 + b.data[i + 2] * 65536 + b.data[i + 3] * 16777216
end

function M.s32(b, i)
  local n = M.u32(b, i)
  return n >= 2147483648 and n - 4294967296 or n
end

function M.set_u32(b, i, v)
  b, i = slot(b, i, 4)
  v = integer(v, "u32")
  if v < 0 or v > 4294967295 then error("u32: value out of range", 2) end
  for k = 0, 3 do b.data[i + k] = v % 256; v = math.floor(v / 256) end
  return b
end

-- A 64-bit word is represented as two unsigned 32-bit halves. This avoids
-- depending on LuaJIT's optional bit module and remains exact on PUC Lua.
function M.s64(b, i)
  local lo = M.u32(b, i)
  local hi = M.s32(b, i + 4)
  return { lo = lo, hi = hi }
end

function M.word_parts(w)
  if type(w) ~= "table" or type(w.lo) ~= "number" or type(w.hi) ~= "number" then
    error("word: expected a 64-bit word", 2)
  end
  return w.lo, w.hi
end

M._Bytes = Bytes
return M
