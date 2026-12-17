-- Signed 62-bit library integers. Four little-endian limbs keep every
-- intermediate exact on both double-only LuaJIT and integer-capable Lua.
local W = require("shen_jit_word")
local M = {}
local function fits(ok)
  if not ok then error("integer overflow", 0) end
end
local zero, ten = W.of(0), W.of(10)
local words = setmetatable({}, {__mode="k"})
local box = {__metatable="library integer"}
local function neg(w) return W.sub(zero, w) end
local function magnitude(w) return w[4] >= 32768 and neg(w) or w end
local function copy(w) return {w[1], w[2], w[3], w[4]} end
function M.is_box(x) return words[x] ~= nil end
function M.to_word(x)
  if words[x] then return copy(words[x]) end
  return W.of(x)
end
function M.from_word(w)
  for i=1,4 do
    assert(type(w[i]) == "number" and w[i] >= 0 and w[i] < 65536 and w[i]%1 == 0, "invalid limb")
  end
  fits(w[4] < 8192 or w[4] >= 57344)
  if magnitude(w)[4] < 32 then return W.to_fixnum(w) end
  local x = setmetatable({}, box)
  words[x] = copy(w)
  return x
end
function M.lt(a,b) return W.lt(M.to_word(a), M.to_word(b)) end
box.__eq = function(a,b)
  return words[a] and words[b] and not M.lt(a,b) and not M.lt(b,a)
end

function M.parse(s)
  assert(type(s) == "string" and s:match("^[+-]?%d+$"), "expected decimal integer")
  local negative = s:sub(1,1) == "-"
  local digits = s:gsub("^[+-]?0*", "")
  local limit = negative and "2305843009213693952" or "2305843009213693951"
  fits(#digits < #limit or (#digits == #limit and digits <= limit))
  local w = zero
  for i=1,#digits do w = W.add(W.mul(w, ten), W.of(digits:byte(i)-48)) end
  return M.from_word(negative and neg(w) or w)
end
function M.decimal(x)
  local signed = M.to_word(x)
  local w, digits = magnitude(signed), ""
  repeat
    local rem = 0
    for i=4,1,-1 do
      local n = rem*65536 + w[i]
      w[i], rem = math.floor(n/10), n%10
    end
    digits = string.char(48+rem) .. digits
  until not W.ult(zero,w)
  return signed[4] >= 32768 and "-"..digits or digits
end
box.__tostring = M.decimal

-- The sum and difference fit in 63 bits before the range check.
function M.add(a,b) return M.from_word(W.add(M.to_word(a), M.to_word(b))) end
function M.sub(a,b) return M.from_word(W.sub(M.to_word(a), M.to_word(b))) end
function M.mul(x,y)
  local a,b = M.to_word(x), M.to_word(y)
  local negative = (a[4] >= 32768) ~= (b[4] >= 32768)
  a,b = magnitude(a),magnitude(b)
  local product = {0,0,0,0,0,0,0,0}
  for i=1,4 do
    for j=1,4 do product[i+j-1] = product[i+j-1] + a[i]*b[j] end
  end
  for i=1,4 do
    product[i+1] = product[i+1] + math.floor(product[i]/65536)
    product[i] = product[i]%65536
  end
  for i=5,8 do fits(product[i] == 0) end
  fits(product[4] < 32768)
  return M.from_word(negative and neg(product) or product)
end

local function divide(x,y)
  local a,b = M.to_word(x),M.to_word(y)
  local negative = a[4] >= 32768
  local opposite = negative ~= (b[4] >= 32768)
  a,b = magnitude(a),magnitude(b)
  assert(W.ult(zero,b), "division by zero")
  local q,r = {0,0,0,0},zero
  for i=61,0,-1 do
    local limb, weight = math.floor(i/16)+1, 2^(i%16)
    r = W.add(r,r)
    r[1] = r[1] + math.floor(a[limb]/weight)%2
    if not W.ult(r,b) then
      r = W.sub(r,b)
      q[limb] = q[limb] + weight
    end
  end
  return opposite and neg(q) or q, negative and neg(r) or r
end
function M.quotient(x,y) return M.from_word(divide(x,y)) end
function M.remainder(x,y)
  local _,r = divide(x,y)
  return M.from_word(r)
end
return M
