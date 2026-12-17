package.path = "./?.lua;" .. package.path

if os.getenv("SHEN_COMPOSE_DICTIONARIES") ~= "1" then
  print("compose dictionaries: skipped (set SHEN_COMPOSE_DICTIONARIES=1)")
  return
end

local shen = require("shen")
shen.boot { quiet = true }
local P, R = shen.prims, shen.runtime
if shen.call("version") ~= "43.9" then
  print("compose dictionaries: skipped (kernel is not 43.9)")
  return
end
local pv = P.GLOBALS["*property-vector*"]
local key, prop = R.intern("compose-dict-key"), R.intern("compose-dict-prop")
assert(P.F["put"](key, prop, 42, pv) == 42)
assert(P.F["get"](key, prop, pv) == 42)
assert(P.F["unput"](key, prop, pv) == key)
local ok = pcall(function() P.F["get"](key, prop, pv) end)
assert(not ok)

-- The generated family really calls the registered Lua helper.
local dump = string.dump(P.F["get"])
assert(dump:find("LUA_DICT_GET", 1, true))

-- Improper/custom values retain the native fallback's error behavior.
local bad = {}
local ok2 = pcall(function() P.F["get"](key, prop, bad) end)
assert(not ok2)
print("compose dictionaries: 7 pass, 0 fail")
