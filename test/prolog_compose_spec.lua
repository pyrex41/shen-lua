-- Opt-in M2 Prolog layer activation. The child boot compiles the generated KL
-- wrappers, checking the actual direct lua.* call path.
local here = arg[0]:gsub("test/[^/]*$", "")
if here == "" then here = "./" end
if os.getenv("SHEN_COMPOSE_PROLOG") ~= "on" and not arg[1] then
  local root = here:sub(1, 1) == "/" and here or ((os.getenv("PWD") or ".") .. "/" .. here)
  local h = assert(io.popen("SHEN_KERNEL=43.9 SHEN_COMPOSE_PROLOG=on luajit " .. root
    .. "test/prolog_compose_spec.lua --child 2>&1", "r"))
  local out = h:read("*a") or ""; h:close()
  io.write(out); os.exit(out:find("prolog compose: 7/7", 1, true) and 0 or 1)
end
package.path = here .. "?.lua;" .. package.path
local P = require("boot")
local C = require("compiler")
P.load_kernel(false)
local original = P.F["shen.deref"]
P.initialise()
if arg[1] == "--probe" then
  local active = P.F["shen.deref"] ~= original
  print("prolog compose active: " .. (active and "yes" or "no"))
  os.exit(0)
end
local pass, fail = 0, 0
local function check(ok, msg)
  if ok then pass = pass + 1 else fail = fail + 1; print("FAIL: " .. msg) end
end
check(P.F["shen.deref"] ~= original, "generated layer replaces kernel deref")
check(C.DIRECT["lua.prolog-deref"] ~= nil, "deref helper is direct-registered")
check(P.F["shen.pvar?"] ~= nil and P.F["shen.bindv"] ~= nil,
  "Prolog wrapper family is loaded")
local vec = P.F["shen.prolog-vector"](8)
local pv = P.F["shen.newpv"](vec)
check(P.F["shen.pvar?"](pv) == true, "wrapped newpv/pvar? preserves soa32 values")

local root = here:sub(1, 1) == "/" and here or ((os.getenv("PWD") or ".") .. "/" .. here)
local function probe(env)
  local cmd = env .. " luajit " .. root .. "test/prolog_compose_spec.lua --probe 2>&1"
  local h = assert(io.popen(cmd, "r")); local out = h:read("*a") or ""; h:close()
  return out
end
local custom = probe("SHEN_KERNEL=43.9 SHEN_COMPOSE_PROLOG=on SHEN_KL_DIR=" .. root .. "klambda/43.9")
check(custom:find("prolog compose active: no", 1, true) ~= nil,
  "custom kernel directory bypasses composed Prolog")
local legacy = probe("SHEN_KERNEL=43.9 SHEN_COMPOSE_PROLOG=on SHEN_PROLOG_ENGINE=legacy")
check(legacy:find("prolog compose active: no", 1, true) ~= nil,
  "native-disabled Prolog bypasses composed layer")
local old = probe("SHEN_COMPOSE_PROLOG=on SHEN_KERNEL=43.7")
check(old:find("prolog compose active: no", 1, true) ~= nil,
  "older kernel bypasses composed Prolog")
print(string.format("prolog compose: %d/%d", pass, pass + fail))
os.exit(fail == 0 and 0 or 1)
