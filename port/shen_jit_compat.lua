-- Small, dependency-free compatibility surface for shen-jit's foundation
-- libraries.  Buffers use zero-based offsets, matching shen-jit's storage ABI.
-- The representation is deliberately private so a later LuaJIT FFI backend can
-- replace it without changing the Shen-facing functions.
local M = {}

local buffer_mt = { __name = "shen-jit.buffer" }
function buffer_mt:__len() return self.n end

local function is_buffer(x) return type(x) == "table" and getmetatable(x) == buffer_mt end
local function memory(x)
  if is_buffer(x) then return x, x.n end
  if type(x) == "string" then return x, #x end
  error("bytes: expected byte buffer")
end

function M.bytes(n)
  assert(type(n) == "number" and n >= 0 and n == math.floor(n), "bytes: length must be a non-negative integer")
  local b = { n = n }
  for i = 0, n - 1 do b[i] = 0 end
  return setmetatable(b, buffer_mt)
end

function M.bytes_length(b)
  local _, n = memory(b)
  return n
end

function M.u8(b, i)
  local x, n = memory(b)
  assert(type(i) == "number" and i >= 0 and i < n and i == math.floor(i), "u8: index out of bounds")
  return is_buffer(x) and x[i] or x:byte(i + 1)
end

function M.u8_set(b, i, value)
  assert(is_buffer(b), "u8!: expected buffer")
  assert(type(i) == "number" and i >= 0 and i < b.n and i == math.floor(i), "u8!: index out of bounds")
  assert(type(value) == "number" and value >= 0 and value <= 255 and value == math.floor(value), "u8!: value out of range")
  b[i] = value
  return b
end

local function range(b, i, width)
  local _, n = memory(b)
  assert(type(i) == "number" and i >= 0 and i + width <= n and i == math.floor(i), "bytes: invalid index")
end
local function uint_le(b, i, width)
  range(b, i, width)
  local v = 0
  for j = width - 1, 0, -1 do v = v * 256 + M.u8(b, i + j) end
  return v
end
local function put_uint_le(b, i, width, v)
  assert(is_buffer(b), "bytes: destination must be writable")
  range(b, i, width)
  assert(type(v) == "number" and v >= 0 and v < 2 ^ (8 * width), "bytes: integer does not fit")
  for j = 0, width - 1 do M.u8_set(b, i + j, v % 256); v = math.floor(v / 256) end
  return b
end
function M.u16(b, i) return uint_le(b, i, 2) end
function M.u32(b, i) return uint_le(b, i, 4) end
function M.s32(b, i)
  local v = uint_le(b, i, 4)
  return v >= 2147483648 and v - 4294967296 or v
end
function M.u16_set(b, i, v) return put_uint_le(b, i, 2, v) end
function M.u32_set(b, i, v) return put_uint_le(b, i, 4, v) end
function M.s32_set(b, i, v)
  assert(type(v) == "number" and v >= -2147483648 and v <= 2147483647 and v == math.floor(v), "bytes: integer does not fit")
  return put_uint_le(b, i, 4, v < 0 and v + 4294967296 or v)
end

local ffi_ok, ffi = pcall(require, "ffi")
local function float_read(b, i, kind)
  range(b, i, kind == "f32" and 4 or 8)
  if ffi_ok and is_buffer(b) then
    local p = ffi.new(kind == "f32" and "float[1]" or "double[1]")
    for j = 0, kind == "f32" and 3 or 7 do ffi.cast("uint8_t*", p)[j] = b[i + j] end
    return p[0]
  end
  assert(string.unpack, "floating-point buffers require LuaJIT FFI or Lua 5.3+")
  local s = M.bytes_to_string(b, i, kind == "f32" and 4 or 8)
  return string.unpack(kind == "f32" and "<f" or "<d", s)
end
local function float_write(b, i, v, kind)
  assert(is_buffer(b), "bytes: destination must be writable")
  range(b, i, kind == "f32" and 4 or 8)
  if ffi_ok then
    local p = ffi.new(kind == "f32" and "float[1]" or "double[1]"); p[0] = v
    for j = 0, kind == "f32" and 3 or 7 do b[i + j] = ffi.cast("uint8_t*", p)[j] end
  else
    local s = string.pack(kind == "f32" and "<f" or "<d", v)
    for j = 1, #s do b[i + j - 1] = s:byte(j) end
  end
  return b
end
function M.f32(b, i) return float_read(b, i, "f32") end
function M.f64(b, i) return float_read(b, i, "f64") end
function M.f32_set(b, i, v) return float_write(b, i, v, "f32") end
function M.f64_set(b, i, v) return float_write(b, i, v, "f64") end

function M.string_to_bytes(s)
  assert(type(s) == "string", "string->bytes: expected string")
  local b = M.bytes(#s)
  for i = 1, #s do b[i - 1] = s:byte(i) end
  return b
end

function M.bytes_to_string(b, start, count)
  local _, n = memory(b)
  start = start or 0
  count = count or (n - start)
  assert(type(start) == "number" and type(count) == "number", "bytes->string: invalid range")
  assert(start >= 0 and count >= 0 and start + count <= n, "bytes->string: range out of bounds")
  local out = {}
  for i = 0, count - 1 do out[i + 1] = string.char(M.u8(b, start + i)) end
  return table.concat(out)
end

function M.copy_bytes(to, to_i, from, from_i, count)
  range(to, to_i, count); range(from, from_i, count)
  assert(is_buffer(to), "copy-bytes: destination must be writable")
  local tmp = {}
  for j = 0, count - 1 do tmp[j] = M.u8(from, from_i + j) end
  for j = 0, count - 1 do to[to_i + j] = tmp[j] end
  return to
end

function M.same(a, b) return rawequal(a, b) end

local function structural_equal(a, b, seen)
  if a == b then return true end
  if type(a) ~= type(b) or type(a) ~= "table" then return false end
  seen = seen or {}
  if seen[a] and seen[a][b] then return true end
  seen[a] = seen[a] or {}; seen[a][b] = true
  local n = math.max(a.n or 0, b.n or 0)
  for i = 1, n do if not structural_equal(a[i], b[i], seen) then return false end end
  for k,v in pairs(a) do
    if k ~= "n" and not structural_equal(v, b[k], seen) then return false end
  end
  return true
end

-- Find a Shen dictionary entry.  The portable representation is an array with
-- buckets at slots 5..capacity+4, where each bucket is a cons list of
-- [key | value] pairs.  Plain Lua tables are accepted for foundation tests.
function M.dict_find(d, key)
  if type(d) ~= "table" then error("dict-find: expected dictionary") end
  local tag = d[2]
  local tag_name = type(tag) == "table" and tag.name or tag
  if tag_name == "shen.dictionary" and type(d[3]) == "number" then
    local cap = d[3]
    local h = d.hash and d.hash(key, cap + 1) or nil
    if h then
      local bucket = d[h + 5]
      while type(bucket) == "table" do
        local pair = bucket[1]
        if type(pair) == "table" and structural_equal(pair[1], key) then return pair end
        bucket = bucket[2]
      end
      return nil
    end
    -- A native Shen dictionary stores its hash function in the runtime, not
    -- in the value.  Scanning buckets is the portable fallback used until a
    -- compose layer supplies the runtime hash callback.  It preserves the
    -- entry ABI and works with Symbol keys whose identity is not string-based.
    for slot = 5, cap + 4 do
      local bucket = d[slot]
      while type(bucket) == "table" do
        local pair = bucket[1]
        if type(pair) == "table" and structural_equal(pair[1], key) then return pair end
        bucket = bucket[2]
      end
    end
    return nil
  end
  if tag_name ~= "shen.dictionary" then return d[key] end
  error("dict-find: malformed dictionary")
end

-- Exact XXH64 (seed zero), using a portable pair of unsigned 32-bit words.
-- Lua 5.1 has no integer type wide enough for this algorithm, so all 64-bit
-- arithmetic is explicitly reduced modulo 2^64.
local TWO32 = 4294967296
local bit_ok, bit = pcall(require, "bit")
local function bxor(a, b)
  if bit_ok then return bit.bxor(a, b) % TWO32 end
  local r, p = 0, 1
  for _ = 1, 32 do local aa, bb = a % 2, b % 2; if aa ~= bb then r = r + p end; a = (a-aa)/2; b = (b-bb)/2; p = p*2 end
  return r
end
local function band(a, b)
  if bit_ok then return bit.band(a, b) % TWO32 end
  local r, p = 0, 1
  for _ = 1, 32 do local aa, bb = a % 2, b % 2; if aa == 1 and bb == 1 then r = r + p end; a = (a-aa)/2; b = (b-bb)/2; p = p*2 end
  return r
end
local function add64(a,b,c,d)
  local lo = a + c
  return lo % TWO32, (b + d + math.floor(lo / TWO32)) % TWO32
end
local function mul64(a,b,c,d)
  local a0,a1,a2,a3 = a%65536, math.floor(a/65536)%65536, b%65536, math.floor(b/65536)%65536
  local c0,c1,c2,c3 = c%65536, math.floor(c/65536)%65536, d%65536, math.floor(d/65536)%65536
  local p0=a0*c0
  local p1=a0*c1+a1*c0+math.floor(p0/65536)
  local p2=a0*c2+a1*c1+a2*c0+math.floor(p1/65536)
  local p3=a0*c3+a1*c2+a2*c1+a3*c0+math.floor(p2/65536)
  return (p0%65536)+(p1%65536)*65536, (p2%65536)+(p3%65536)*65536
end
local function rotl(lo,hi,r)
  r=r%64; if r==0 then return lo,hi end
  if r<32 then local m=2^(32-r); return (lo%m)*2^r+math.floor(hi/m), (hi%m)*2^r+math.floor(lo/m) end
  r=r-32; local m=2^(32-r); return (hi%m)*2^r+math.floor(lo/m), (lo%m)*2^r+math.floor(hi/m)
end
local function shr(lo,hi,r)
  if r==0 then return lo,hi end
  if r<32 then return math.floor(lo/2^r)+math.floor(hi%2^r)*2^(32-r), math.floor(hi/2^r) end
  return math.floor(hi/2^(r-32)), 0
end
local function xor64(a,b,c,d) return bxor(a,c),bxor(b,d) end
local function pair_add(lo,hi,nlo,nhi) return add64(lo,hi,nlo,nhi) end
local P1L,P1H=2246822535,2654435761
local P2L,P2H=668265295,3266489917
local P3L,P3H=2654435833,374761393
local P4L,P4H=3266489955,2246822519
local P5L,P5H=374761413,668265263
local function read32(x,i) return M.u8(x,i)+M.u8(x,i+1)*256+M.u8(x,i+2)*65536+M.u8(x,i+3)*16777216 end
local function read64(x,i) return read32(x,i),read32(x,i+4) end
local function round64(lo,hi,kl,kh)
  kl,kh=mul64(kl,kh,P2L,P2H); lo,hi=add64(lo,hi,kl,kh); lo,hi=rotl(lo,hi,31); return mul64(lo,hi,P1L,P1H)
end
local function merge(lo,hi,kl,kh)
  local a,b=round64(0,0,kl,kh); a,b=bxor(lo,a),bxor(hi,b); a,b=mul64(a,b,P1L,P1H); return add64(a,b,P4L,P4H)
end
local function xxh_one(x,start,len)
  local p=start; local hL,hH
  if len>=32 then
    local aL,aH=add64(P1L,P1H,P2L,P2H); local bL,bH=P2L,P2H
    local cL,cH=0,0; local dL,dH= -P1L % TWO32, TWO32-P1H-1
    while p<=start+len-32 do
      aL,aH=round64(aL,aH,read64(x,p)); p=p+8; bL,bH=round64(bL,bH,read64(x,p)); p=p+8
      cL,cH=round64(cL,cH,read64(x,p)); p=p+8; dL,dH=round64(dL,dH,read64(x,p)); p=p+8
    end
    hL,hH=rotl(aL,aH,1); local qL,qH=rotl(bL,bH,7); hL,hH=add64(hL,hH,qL,qH); qL,qH=rotl(cL,cH,12); hL,hH=add64(hL,hH,qL,qH); qL,qH=rotl(dL,dH,18); hL,hH=add64(hL,hH,qL,qH)
    hL,hH=merge(hL,hH,aL,aH); hL,hH=merge(hL,hH,bL,bH); hL,hH=merge(hL,hH,cL,cH); hL,hH=merge(hL,hH,dL,dH)
  else hL,hH=P5L,P5H end
  hL,hH=add64(hL,hH,len,0)
  while p+8<=start+len do local kL,kH=round64(0,0,read64(x,p)); hL,hH=bxor(hL,kL),bxor(hH,kH); hL,hH=rotl(hL,hH,27); hL,hH=mul64(hL,hH,P1L,P1H); hL,hH=add64(hL,hH,P4L,P4H); p=p+8 end
  if p+4<=start+len then local k=read32(x,p); local kL,kH=mul64(k,0,P1L,P1H); hL,hH=xor64(hL,hH,kL,kH); hL,hH=rotl(hL,hH,23); hL,hH=mul64(hL,hH,P2L,P2H); hL,hH=add64(hL,hH,P3L,P3H); p=p+4 end
  while p<start+len do local zL,zH=mul64(M.u8(x,p),0,P5L,P5H); hL,hH=xor64(hL,hH,zL,zH); hL,hH=rotl(hL,hH,11); hL,hH=mul64(hL,hH,P1L,P1H); p=p+1 end
  local qL,qH=shr(hL,hH,33); hL,hH=xor64(hL,hH,qL,qH); hL,hH=mul64(hL,hH,P2L,P2H)
  qL,qH=shr(hL,hH,29); hL,hH=xor64(hL,hH,qL,qH); hL,hH=mul64(hL,hH,P3L,P3H)
  qL,qH=shr(hL,hH,32); hL,hH=xor64(hL,hH,qL,qH); return hL,hH
end
function M.xxh64(to, from, start, width, count)
  assert(is_buffer(to), "xxh64: destination must be writable")
  start, width, count = start or 0, width or 0, count or 0
  range(to, 0, count * 8); range(from, start, width * count)
  for k = 0, count - 1 do local lo,hi=xxh_one(from,start+k*width,width); for j=0,3 do to[k*8+j]=math.floor(lo/256^j)%256; to[k*8+4+j]=math.floor(hi/256^j)%256 end end
  return to
end

function M.pvar_offset(p)
  if type(p) == "table" and type(p[2]) == "table" and p[2].name == "shen.pvar" and type(p[3]) == "number" then return p[3] end
  error("pvar-offset: expected prolog variable")
end

function M.primitives()
  return {
    ["shen-jit.bytes"] = M.bytes,
    ["shen-jit.bytes-length"] = M.bytes_length,
    ["shen-jit.u8"] = M.u8,
    ["shen-jit.u8!"] = M.u8_set,
    ["shen-jit.u16"] = M.u16, ["shen-jit.u16!"] = M.u16_set,
    ["shen-jit.u32"] = M.u32, ["shen-jit.u32!"] = M.u32_set,
    ["shen-jit.s32"] = M.s32, ["shen-jit.s32!"] = M.s32_set,
    ["shen-jit.f32"] = M.f32, ["shen-jit.f32!"] = M.f32_set,
    ["shen-jit.f64"] = M.f64, ["shen-jit.f64!"] = M.f64_set,
    ["shen-jit.string->bytes"] = M.string_to_bytes,
    ["shen-jit.bytes->string"] = M.bytes_to_string,
    ["shen-jit.same?"] = M.same,
    ["shen-jit.dict-find"] = M.dict_find,
    ["shen-jit.pvar-offset"] = M.pvar_offset,
    ["shen-jit.copy-bytes"] = M.copy_bytes,
    ["shen-jit.xxh64"] = M.xxh64,
  }
end

return M
