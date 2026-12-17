-- Exact 64-bit word operations for the shen-jit compatibility layer.
-- Words are four little-endian 16-bit limbs. Keeping limbs below 2^53 makes
-- this implementation identical on LuaJIT and PUC Lua 5.4.
local M = {}
local MOD = 65536
local U32 = 4294967296
-- LuaJIT stores Shen numbers as IEEE-754 doubles.  This is the largest
-- signed integer for which every value is representable, even though the
-- word implementation itself remains exact over all 64 bits.
M.MAX_EXACT_FIXNUM = 9007199254740991

local function valid(w)
  return type(w) == "table" and w[1] and w[2] and w[3] and w[4]
end
local function clone(w) return { w[1], w[2], w[3], w[4] } end
local function norm(w)
  for i = 1, 4 do w[i] = w[i] % MOD end
  return w
end

local function from_number(n)
  if type(n) ~= "number" or n ~= math.floor(n) or n < -M.MAX_EXACT_FIXNUM or n > M.MAX_EXACT_FIXNUM then
    error("word.of: expected an exact fixnum", 2)
  end
  local w = {}
  local negative = n < 0
  if negative then n = -n end
  for i = 1, 4 do w[i] = n % MOD; n = math.floor(n / MOD) end
  if negative then
    for i = 1, 4 do w[i] = 65535 - w[i] end
    local carry = 1
    for i = 1, 4 do local x = w[i] + carry; w[i] = x % MOD; carry = math.floor(x / MOD) end
  end
  return w
end

local function to_unsigned(w)
  return w[1] + w[2] * MOD + w[3] * 4294967296 + w[4] * 281474976710656
end
local function to_signed(w)
  if w[4] < 32768 then return w[1] + w[2] * MOD + w[3] * 4294967296 + w[4] * 281474976710656 end
  local c = { 65535 - w[1], 65535 - w[2], 65535 - w[3], 65535 - w[4] }
  local carry = 1
  for i = 1, 4 do local x = c[i] + carry; c[i] = x % MOD; carry = math.floor(x / MOD) end
  return -(c[1] + c[2] * MOD + c[3] * 4294967296 + c[4] * 281474976710656)
end

function M.of(n) return from_number(n) end
function M.to_fixnum(w)
  if not valid(w) then error("word.to-fixnum: expected a word", 2) end
  local n = to_signed(w)
  if n < -M.MAX_EXACT_FIXNUM or n > M.MAX_EXACT_FIXNUM then
    error("word.to-fixnum: overflow (LuaJIT exact fixnum limit is 2^53-1)", 2)
  end
  return n
end
function M.to_float(w)
  if not valid(w) then error("word.to-float: expected a word", 2) end
  return to_signed(w) + 0.0
end

function M.add(a, b)
  local r, c = {}, 0
  for i = 1, 4 do local x = a[i] + b[i] + c; r[i] = x % MOD; c = math.floor(x / MOD) end
  return r
end
function M.sub(a, b)
  local r, c = {}, 0
  for i = 1, 4 do local x = a[i] - b[i] - c; if x < 0 then x, c = x + MOD, 1 else c = 0 end; r[i] = x end
  return r
end
function M.mul(a, b)
  local r = { 0, 0, 0, 0 }
  for i = 1, 4 do
    local carry = 0
    for j = 1, 5 - i do
      local x = r[i + j - 1] + a[i] * b[j] + carry
      r[i + j - 1] = x % MOD; carry = math.floor(x / MOD)
    end
  end
  return r
end

local function bitop(a, b, op)
  local r = 0
  for i = 0, 15 do
    local aa, bb = math.floor(a / 2 ^ i) % 2, math.floor(b / 2 ^ i) % 2
    local v = op(aa, bb)
    r = r + v * 2 ^ i
  end
  return r
end
local function band(a, b) return bitop(a, b, function(x, y) return x * y end) end
local function bor(a, b) return bitop(a, b, function(x, y) return (x + y > 0) and 1 or 0 end) end
local function bxor(a, b) return bitop(a, b, function(x, y) return (x + y) % 2 end) end
function M.band(a, b) local r = {}; for i = 1, 4 do r[i] = band(a[i], b[i]) end; return r end
function M.bor(a, b) local r = {}; for i = 1, 4 do r[i] = bor(a[i], b[i]) end; return r end
function M.bxor(a, b) local r = {}; for i = 1, 4 do r[i] = bxor(a[i], b[i]) end; return r end
function M.bnot(a) local r = {}; for i = 1, 4 do r[i] = 65535 - a[i] end; return r end

local function shift(a, n, arithmetic)
  local right = n < 0
  n = math.abs(n) % 64
  if n == 0 then return clone(a) end
  local r = { 0, 0, 0, 0 }
  if not right then
    local q, b = math.floor(n / 16), n % 16
    for i = 4, 1, -1 do local j = i - q; if j >= 1 then r[i] = r[i] + a[j] * 2 ^ b; if b > 0 and j > 1 then r[i] = r[i] + math.floor(a[j - 1] / 2 ^ (16 - b)) end; r[i] = r[i] % MOD end end
  else
    local q, b = math.floor(n / 16), n % 16
    for i = 1, 4 do local j = i + q; if j <= 4 then r[i] = math.floor(a[j] / 2 ^ b); if b > 0 and j < 4 then r[i] = r[i] + (a[j + 1] % 2 ^ b) * 2 ^ (16 - b) end end end
    if arithmetic and a[4] >= 32768 then for i = 4, 1, -1 do if r[i] == 0 then r[i] = 65535 else r[i] = r[i] + (65535 - r[i]) * 0; break end end end
  end
  return norm(r)
end
function M.shl(a, n) return shift(a, n % 64, false) end
function M.shr(a, n) return shift(a, -(n % 64), false) end
function M.sar(a, n)
  n = n % 64
  local r = shift(a, -n, false)
  if n > 0 and a[4] >= 32768 then
    for bit = 64 - n, 63 do
      local limb, off = math.floor(bit / 16) + 1, bit % 16
      r[limb] = r[limb] + (math.floor(r[limb] / 2 ^ off) % 2 == 0 and 2 ^ off or 0)
    end
  end
  return r
end
function M.rotl(a, n) n = n % 64; return M.bor(shift(a, n, false), shift(a, n - 64, false)) end
function M.rotr(a, n) return M.rotl(a, -n) end
function M.lt(a, b)
  local ah, bh = a[4] >= 32768 and a[4] - 65536 or a[4], b[4] >= 32768 and b[4] - 65536 or b[4]
  if ah ~= bh then return ah < bh end
  return M.ult(a, b)
end
function M.ult(a, b) for i = 4, 1, -1 do if a[i] ~= b[i] then return a[i] < b[i] end end; return false end
function M.le(a, b) return M.lt(a, b) or a[1] == b[1] and a[2] == b[2] and a[3] == b[3] and a[4] == b[4] end
function M.ule(a, b) return M.ult(a, b) or a[1] == b[1] and a[2] == b[2] and a[3] == b[3] and a[4] == b[4] end
function M.hex(a) local s = {}; for i = 4, 1, -1 do s[#s + 1] = string.format("%04x", a[i]) end; return table.concat(s) end

return M
