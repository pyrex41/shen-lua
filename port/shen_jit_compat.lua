-- Small, dependency-free compatibility surface for shen-jit's foundation
-- libraries.  Buffers use zero-based offsets, matching shen-jit's storage ABI.
-- The representation is deliberately private so a later LuaJIT FFI backend can
-- replace it without changing the Shen-facing functions.
local M = {}

local buffer_mt = { __name = "shen-jit.buffer" }
function buffer_mt:__len() return self.n end

local function is_buffer(x) return type(x) == "table" and getmetatable(x) == buffer_mt end

function M.bytes(n)
  assert(type(n) == "number" and n >= 0 and n == math.floor(n), "bytes: length must be a non-negative integer")
  local b = { n = n }
  for i = 0, n - 1 do b[i] = 0 end
  return setmetatable(b, buffer_mt)
end

function M.bytes_length(b)
  assert(is_buffer(b), "bytes-length: expected buffer")
  return b.n
end

function M.u8(b, i)
  assert(is_buffer(b), "u8: expected buffer")
  assert(type(i) == "number" and i >= 0 and i < b.n and i == math.floor(i), "u8: index out of bounds")
  return b[i]
end

function M.u8_set(b, i, value)
  assert(is_buffer(b), "u8!: expected buffer")
  assert(type(i) == "number" and i >= 0 and i < b.n and i == math.floor(i), "u8!: index out of bounds")
  assert(type(value) == "number" and value >= 0 and value <= 255 and value == math.floor(value), "u8!: value out of range")
  b[i] = value
  return b
end

function M.string_to_bytes(s)
  assert(type(s) == "string", "string->bytes: expected string")
  local b = M.bytes(#s)
  for i = 1, #s do b[i - 1] = s:byte(i) end
  return b
end

function M.bytes_to_string(b, start, count)
  assert(is_buffer(b), "bytes->string: expected buffer")
  start = start or 0
  count = count or (b.n - start)
  assert(type(start) == "number" and type(count) == "number", "bytes->string: invalid range")
  assert(start >= 0 and count >= 0 and start + count <= b.n, "bytes->string: range out of bounds")
  local out = {}
  for i = 0, count - 1 do out[i + 1] = string.char(b[start + i]) end
  return table.concat(out)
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
  end
  return d[key]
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
    ["shen-jit.string->bytes"] = M.string_to_bytes,
    ["shen-jit.bytes->string"] = M.bytes_to_string,
    ["shen-jit.same?"] = M.same,
    ["shen-jit.dict-find"] = M.dict_find,
    ["shen-jit.pvar-offset"] = M.pvar_offset,
  }
end

return M
