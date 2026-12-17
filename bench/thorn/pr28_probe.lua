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
