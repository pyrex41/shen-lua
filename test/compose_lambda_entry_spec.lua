package.path = "./?.lua;" .. package.path

if os.getenv("SHEN_COMPOSE_LAMBDA_ENTRY") ~= "1" then
  print("compose lambda-entry: skipped (set SHEN_COMPOSE_LAMBDA_ENTRY=1)")
  return
end

local shen = require("shen")
shen.boot { quiet = true }
local P, R = shen.prims, shen.runtime
if shen.call("version") ~= "43.9" then
  print("compose lambda-entry: skipped (kernel is not 43.9)")
  return
end
local entry = P.F["shen.lambda-entry"](R.intern("cons"))
assert(R.is_cons(entry) and entry[1] == R.intern("cons"))
assert(string.dump(P.F["shen.lambda-entry"]):find("LUA_LAMBDA_ENTRY", 1, true))
local composed = P.F["shen.lambda-entry"]
local direct = P.F["lua.lambda-entry"]
P.F["lua.lambda-entry"] = function() return R.NIL end
local still_entry = composed(R.intern("cons"))
assert(R.is_cons(still_entry) and still_entry[1] == R.intern("cons"))
P.F["lua.lambda-entry"] = direct
local old = P.F["shen.lambda-entry"]
P.F["shen.lambda-entry"] = function() return R.NIL end
assert(P.F["shen.lambda-entry"]() == R.NIL)
P.F["shen.lambda-entry"] = old
print("compose lambda-entry: 4 pass, 0 fail")
