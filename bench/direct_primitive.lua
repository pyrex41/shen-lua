-- Compare an explicitly direct Lua primitive with the ordinary F-table path.
-- Usage: luajit bench/direct_primitive.lua [iterations]
local shen = require("shen")
shen.boot { quiet = true }
local P = shen.prims
local N = tonumber(arg[1]) or 10000000
local direct_n = 0
P.defdirect("lua.bench-direct", 1, function(x)
  direct_n = direct_n + 1
  return x + 1
end, "LUA_BENCH_DIRECT")
P.defprim("lua.bench-table", 1, function(x) return x + 1 end)
local R = shen.runtime
P.eval(R.read_all("(defun bench-direct (X) (lua.bench-direct X))")[1])
P.eval(R.read_all("(defun bench-table (X) (lua.bench-table X))")[1])
local clock = os.clock
local function run(name)
  local f = P.F[name]
  local x = 0
  local t = clock()
  for _ = 1, N do x = f(x) end
  return x, clock() - t
end
local a, ta = run("bench-direct")
local b, tb = run("bench-table")
assert(a == N and b == N)
print(string.format("iterations=%d direct=%.6fs table=%.6fs ratio=%.3f", N, ta, tb, ta / tb))
