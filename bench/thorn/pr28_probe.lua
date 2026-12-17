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
local function exists(name)
  return S.prims.F[name] ~= nil
end
local required = {
  "shen-jit.function", "shen-jit.same?", "shen-jit.dict-find",
  "shen-jit.deref=", "shen-jit.reserve-pvars", "shen-jit.gc-pvars",
  "shen-jit.filled-vector", "shen-jit.fixnum?",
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
  if not ok then error("THORN load failed for " .. path .. ": " .. tostring(err)) end
end
load(root .. "/.deps/kernel/lib/thorn/datatypes.shen")
load(root .. "/.deps/kernel/lib/thorn/THORN20.shen")
load(root .. "/tools/thorn-memo.shen")
S.eval("(thorn.memo.enable)")
load(problem)
local ok, result = pcall(S.eval, "(<-kb (steamroller))")
if not ok then error("specialized THORN query failed: " .. tostring(result)) end
print("PR28 specialized query result: " .. tostring(result))
