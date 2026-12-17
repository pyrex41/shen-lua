-- Compare the same Lua implementation through a composed direct call and an
-- native installation without an intermediate wrapper. Measurements are interleaved to reduce drift.
-- Usage: luajit bench/direct_primitive.lua [iterations] [samples] [-joff]
local iterations = tonumber(arg[1]) or 1000000
local samples = tonumber(arg[2]) or 7
local jit_off = arg[3] == "-joff" or arg[1] == "-joff"
if jit_off and jit then jit.off() end

local shen = require("shen")
shen.boot { quiet = true }
local P, R = shen.prims, shen.runtime
local impl = function(x) return x + 1 end
P.defdirect("lua.bench-direct", 1, impl, "LUA_BENCH_DIRECT")
P.defprim("lua.bench-table", 1, impl)
P.eval(R.read_all("(defun bench-direct (X) (lua.bench-direct X))")[1])
P.eval(R.read_all("(defun caller-composed (X) (bench-direct X))")[1])
P.eval(R.read_all("(defun caller-native (X) (lua.bench-table X))")[1])

local function run(name)
  local f = P.F[name]
  local x = 0
  local t = os.clock()
  for _ = 1, iterations do x = f(x) end
  assert(x == iterations)
  return os.clock() - t
end
local direct, table_path = {}, {}
for i = 1, samples do
  if i % 2 == 1 then
    direct[i], table_path[i] = run("caller-composed"), run("caller-native")
  else
    table_path[i], direct[i] = run("caller-native"), run("caller-composed")
  end
end
local function sorted(xs)
  local out = {}
  for i, v in ipairs(xs) do out[i] = v end
  table.sort(out)
  return out
end
local function stats(xs)
  local s = sorted(xs)
  return s[1], s[math.floor((#s + 1) / 2)]
end
local dmin, dmed = stats(direct)
local tmin, tmed = stats(table_path)
print(string.format("iterations=%d samples=%d jit=%s direct_min=%.6f direct_median=%.6f table_min=%.6f table_median=%.6f ratio_min=%.3f ratio_median=%.3f",
  iterations, samples, jit_off and "off" or "on", dmin, dmed, tmin, tmed, dmin / tmin, dmed / tmed))
