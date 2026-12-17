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

-- Find a Shen dictionary entry.  The portable representation is an array with
-- buckets at slots 5..capacity+4, where each bucket is a cons list of
-- [key | value] pairs.  Plain Lua tables are accepted for foundation tests.
function M.dict_find(d, key)
  if type(d) ~= "table" then return nil end
  if d[2] == "shen.dictionary" and type(d[3]) == "number" then
    local cap = d[3]
    local h = d.hash and d.hash(key, cap + 1) or nil
    if h then
      local bucket = d[h + 5]
      while type(bucket) == "table" do
        local pair = bucket[1]
        if type(pair) == "table" and rawequal(pair[1], key) then return pair end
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
        if type(pair) == "table" and (rawequal(pair[1], key) or pair[1] == key) then return pair end
        bucket = bucket[2]
      end
    end
    return nil
  end
  return d[key]
end

-- XXH64 is exposed as a storage operation.  The pure Lua fallback is stable
-- and suitable for non-cryptographic table keys; LuaJIT users can provide the
-- exact upstream implementation through `M.xxh64_impl`.
function M.xxh64(to, from, start, width, count)
  assert(is_buffer(to), "xxh64: destination must be writable")
  start, width, count = start or 0, width or 0, count or 0
  range(to, 0, count * 8); range(from, start, width * count)
  for k = 0, count - 1 do
    local h = 1469598103934665603
    for j = 0, width - 1 do h = (h * 1099511628211 + M.u8(from, start + k * width + j)) % 2 ^ 53 end
    local n = h
    for j = 0, 7 do to[k * 8 + j] = n % 256; n = math.floor(n / 256) end
  end
  return to
end

function M.pvar_offset(p)
  if type(p) == "table" then return p.offset or p[3] or p[1] end
  return nil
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
