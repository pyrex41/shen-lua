-- Probe the optional THORN PR28 specialization without changing the default
-- shen-lua primitive table. Missing shen-jit operations are a hard DEFERRED.
local root = os.getenv("SHEN_THORN_ROOT")
local problem = arg[1]
if not root or not problem then
  io.stderr:write("usage: SHEN_THORN_ROOT=PR28_ROOT luajit bench/thorn/pr28_probe.lua PROBLEM\n")
  os.exit(2)
end
local S = require("shen")
S.boot{quiet=true}
-- These four operations have direct, portable meanings and are safe to expose
-- for this experiment. We intentionally do not emulate pvar reservation,
-- arena GC, or native dictionary lookup. Those depend on shen-jit's tagged
-- heap representation and remain an explicit DEFERRED boundary below.
local P, R = S.prims, S.runtime
P.defprim("shen-jit.function", 1, function(sym)
  local name = R.is_symbol(sym) and sym.name
  if type(sym) == "function" then return sym end
  return name and P.F[name] or P.F["shen.f-error"](sym)
end)
P.defprim("shen-jit.same?", 2, function(a, b) return a == b end)
P.defprim("shen-jit.fixnum?", 1, function(n)
  return type(n) == "number" and n == math.floor(n) and n >= -2147483648 and n <= 2147483647
end)
P.defprim("shen-jit.filled-vector", 2, function(n, value)
  if type(n) ~= "number" or n < 0 or n ~= math.floor(n) then
    return P.F["absvector"](n)
  end
  local v = P.F["absvector"](n)
  for i = 0, n - 1 do v[i + 2] = value end
  return v
end)
P.defprim("shen-jit.quotient", 2, function(a, b)
  local q = math.modf(a / b)
  return q
end)
P.defprim("shen-jit.remainder", 2, function(a, b)
  local q = math.modf(a / b)
  return a - q * b
end)
P.defprim("shen-jit.dict-find", 2, function(dict, key)
  local index = P.F["shen.dict-index"](dict, key)
  local bucket = dict[index + 5]
  while bucket ~= R.NIL do
    if not R.is_cons(bucket) then return P.F["shen.f-error"](dict) end
    local entry = bucket[1]
    if R.is_cons(entry) and P.F["="](entry[1], key) then return entry end
    bucket = bucket[2]
  end
  return R.NIL
end)
P.defprim("shen-jit.deref=", 3, function(a, b, bindings)
  local deref = P.F["shen.deref"]
  local function eq(x, y)
    x, y = deref(x, bindings), deref(y, bindings)
    if P.F["="](x, y) then return true end
    if R.is_cons(x) and R.is_cons(y) then
      return eq(x[1], y[1]) and eq(x[2], y[2])
    end
    return false
  end
  return eq(a, b)
end)
P.defprim("shen-jit.reserve-pvars", 3, function(bindings, marker, count)
  local first = bindings[3]
  local newpv = P.F["shen.newpv"]
  for _ = 1, count do newpv(bindings) end
  return first
end)
P.defprim("shen-jit.gc-pvars", 3, function(bindings, result, count)
  local gc = P.F["shen.gc"]
  for _ = 1, count do result = gc(bindings, result) end
  return result
end)
local function exists(name)
  return S.prims.F[name] ~= nil
end
local required = {
  "shen-jit.function", "shen-jit.same?", "shen-jit.dict-find",
  "shen-jit.deref=", "shen-jit.reserve-pvars", "shen-jit.gc-pvars",
  "shen-jit.filled-vector", "shen-jit.fixnum?", "shen-jit.quotient",
  "shen-jit.remainder",
}
local missing = {}
for _, name in ipairs(required) do
  if not exists(name) then missing[#missing + 1] = name end
end
if #missing > 0 then
  print("DEFERRED PR28 shen-jit capabilities missing: " .. table.concat(missing, ", "))
  os.exit(3)
end
local function load(path)
  local ok, err = pcall(S.call, "load", path)
  if not ok then
    io.stderr:write("DEFERRED THORN load failed for ", path, "\n")
    os.exit(4)
  end
end
load(root .. "/.deps/kernel/lib/thorn/datatypes.shen")
load(root .. "/.deps/kernel/lib/thorn/THORN20.shen")
load(root .. "/tools/thorn-memo.shen")
local enabled, enable_err = pcall(S.eval, "(thorn.memo.enable)")
if not enabled then
  io.stderr:write("DEFERRED PR28 memo enable failed\n")
  os.exit(4)
end
load(problem)
local ok, result = pcall(S.eval, "(<-kb (steamroller))")
if not ok then
  io.stderr:write("DEFERRED specialized THORN query failed\n")
  os.exit(5)
end
print("PR28 specialized query result: " .. tostring(result))
