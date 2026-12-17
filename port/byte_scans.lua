-- Portable implementations of shen-jit/lib/bytes.shen's native scans.
-- Ranges are half-open and offsets are zero-based. Storage may be a Lua string
-- for read-only operations or a table of bytes for mutable operations.
local M = {}
local function byte(b,i)
  if type(b) == "string" then return b:byte(i+1) end
  return b[i]
end
local function length(b) return type(b) == "string" and #b or (b.n or #b) end
local function check(b,a,e) assert(a >= 0 and e >= a and e <= length(b), "bytes: invalid range") end
local function mutable(b) assert(type(b) == "table", "bytes: destination must be writable") end
local function put(b,i,v) b[i] = v end

function M.find(b, at, ending, value)
  check(b,at,ending); if value < 0 or value > 255 then return ending end
  for i=at,ending-1 do if byte(b,i) == value then return i end end
  return ending
end

local function member(c,v)
  local i = math.floor(v / 8)
  return i < #c and math.floor(c:byte(i+1) / 2^(v%8)) % 2 == 1
end
function M.class(members)
  local bits = {}
  for i=0,31 do bits[i] = 0 end
  local function add(lo,hi)
    assert(lo >= 0 and hi <= 255 and lo <= hi, "bytes.class: invalid range")
    for v=lo,hi do local i=math.floor(v/8); bits[i] = bits[i] + 2^(v%8) end
  end
  for _,m in ipairs(members) do
    if type(m)=="number" then add(m,m)
    elseif type(m)=="string" then for i=1,#m do add(m:byte(i),m:byte(i)) end
    elseif type(m)=="table" then add(m[1],m[2])
    else error("bytes.class: invalid member") end
  end
  local out={}; for i=0,31 do out[i+1]=string.char(bits[i]) end
  for i=33,96 do out[i]=string.char(0) end
  return table.concat(out)
end
function M.class_not(c)
  assert(#c >= 32, "bytes.class: invalid class")
  local out={}; for i=1,32 do out[i]=string.char(255-c:byte(i)) end
  for i=33,96 do out[i]=string.char(0) end
  return table.concat(out)
end
function M.span(b,at,ending,c)
  check(b,at,ending); for i=at,ending-1 do if not member(c,byte(b,i)) then return i end end; return ending
end
function M.span_back(b,start,ending,c)
  check(b,start,ending); for i=ending-1,start,-1 do if not member(c,byte(b,i)) then return i+1 end end; return start
end
function M.lower_mut(b,at,ending)
  mutable(b); check(b,at,ending); for i=at,ending-1 do local v=byte(b,i); if v>=65 and v<=90 then put(b,i,v+32) end end; return b
end
function M.lower(s)
  local b={n=#s}; for i=1,#s do b[i-1]=s:byte(i) end; return M.to_string(M.lower_mut(b,0,#s),0,#s)
end
function M.to_string(b,at,ending)
  check(b,at,ending); local out={}; for i=at,ending-1 do out[#out+1]=string.char(byte(b,i)) end; return table.concat(out)
end
function M.hex(b,at,ending)
  check(b,at,ending); local out={}; for i=at,ending-1 do out[#out+1]=string.format("%02x",byte(b,i)) end; return table.concat(out)
end
local function nibble(v)
  if v>=48 and v<=57 then return v-48 end
  if v>=97 and v<=102 then return v-87 end
  if v>=65 and v<=70 then return v-55 end
end
function M.unhex_mut(to,idx,b,at,ending)
  mutable(to); check(b,at,ending); assert(idx >= 0 and idx + math.floor((ending-at)/2) <= length(to), "bytes.unhex!: destination is too small"); if (ending-at)%2==1 then return nil end
  local k=idx
  for i=at,ending-1,2 do local hi,lo=nibble(byte(b,i)),nibble(byte(b,i+1)); if not hi or not lo then return nil end; put(to,k,hi*16+lo); k=k+1 end
  return to
end
function M.decimal(b,at,ending,limit)
  check(b,at,ending); if at>=ending then return -1 end
  local E = require("port.exact_fixnum")
  if E.is_box(limit) then
    local tens,units = E.quotient(limit,10),E.remainder(limit,10)
    local value = 0
    for i=at,ending-1 do
      local d = byte(b,i)-48
      if d<0 or d>9 then return -1 end
      if E.lt(tens,value) or (value==tens and d>units) then return -2 end
      value = E.add(E.mul(value,10),d)
    end
    return value
  end
  local tens=math.floor(limit/10); local units=limit%10; local v=0
  for i=at,ending-1 do local d=byte(b,i)-48; if d<0 or d>9 then return -1 end; if v>tens or (v==tens and d>units) then return -2 end; v=v*10+d end
  return v
end
return M
