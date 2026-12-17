-- Dictionary-family benchmark. Run once with SHEN_COMPOSE_DICTIONARIES unset
-- and once with it set to 1, on the same kernel and interpreter.
--   SHEN_KERNEL=43.9 SHEN_FASL=off luajit bench/dictionaries_ab.lua 100000 7
local n, samples = tonumber(arg[1]) or 100000, tonumber(arg[2]) or 7
local shen = require("shen")
shen.boot { quiet = true }
local P, R = shen.prims, shen.runtime
local pv = P.GLOBALS["*property-vector*"]
local key, prop = R.intern("bench-dict-key"), R.intern("bench-dict-prop")
P.F["put"](key, prop, 1, pv)
local function run()
  local t = os.clock(); local x
  for _ = 1, n do x = P.F["get"](key, prop, pv) end
  assert(x == 1)
  return os.clock() - t
end
local xs = {}
for i = 1, samples do xs[i] = run() end
table.sort(xs)
print(string.format("kernel=%s composed=%s n=%d min=%.6f median=%.6f",
  shen.call("version"), os.getenv("SHEN_COMPOSE_DICTIONARIES") == "1" and "yes" or "no",
  n, xs[1], xs[math.floor((#xs + 1) / 2)]))
