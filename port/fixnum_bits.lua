-- Shen/JIT fixnums have 62 value bits. Work in limbs and reject results
-- outside the exact Lua number range at the primitive boundary.
local W = require("shen_jit_word")
local E = require("port.exact_fixnum")
local M = {}
local function signed(w)
  w[4] = w[4] % 16384
  if w[4] >= 8192 then w[4] = w[4] + 49152 end
  return E.from_word(w)
end
local function count(n)
  assert(type(n) == "number" and n == math.floor(n) and n >= 0 and n < 62,
         "invalid shift")
  return n
end
M["bit-and"] = function(a,b) return signed(W.band(E.to_word(a),E.to_word(b))) end
M["bit-or"] = function(a,b) return signed(W.bor(E.to_word(a),E.to_word(b))) end
M["bit-xor"] = function(a,b) return signed(W.bxor(E.to_word(a),E.to_word(b))) end
M["bit-not"] = function(a) return signed(W.bnot(E.to_word(a))) end
M["shift-left"] = function(a,n) return signed(W.shl(E.to_word(a),count(n))) end
M["shift-right"] = function(a,n) return signed(W.sar(E.to_word(a),count(n))) end
local function bit(w,i)
  return math.floor(w[1+math.floor(i/16)] / 2^(i%16)) % 2
end
function M.popcount(a)
  local w,n = E.to_word(a),0
  for i=0,61 do n = n + bit(w,i) end
  return n
end
function M.clz(a)
  local w = E.to_word(a)
  for i=61,0,-1 do if bit(w,i) == 1 then return 61-i end end
  return 62
end
function M.ctz(a)
  local w = E.to_word(a)
  for i=0,61 do if bit(w,i) == 1 then return i end end
  return 62
end
function M.rotate32(a,n)
  local w = E.to_word(a)
  w[3], w[4] = w[1], w[2]
  local r = W.rotl(w,count(n))
  return r[1] + r[2]*65536
end
function M.bswap32(a)
  local w = E.to_word(a)
  local function swap(x) return (x%256)*256 + math.floor(x/256) end
  return swap(w[1])*65536 + swap(w[2])
end
return M
