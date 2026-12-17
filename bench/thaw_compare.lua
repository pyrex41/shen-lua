-- Compare the fixed-arity thaw path with the historical variadic path.
-- Run from the repository root with
--   luajit bench/thaw_compare.lua
local shen = require("shen")
shen.boot{quiet=true}
local P = shen.prims
local R = shen.runtime
local thunk = P.ENV.BIND(function(a, b, c) return a + b + c end, 1, 2, 3)
local function run(n)
  local v = 0
  local t0 = os.clock()
  for _ = 1, n do v = v + P.APP(thunk) end
  return v, (os.clock() - t0) * 1000
end
local n = tonumber(arg[1]) or 1000000
local got, ms = run(n)
assert(got == n * 6)
print(("thaw captures=3 calls=%d result=%d cpu_ms=%.3f"):format(n, got, ms))
