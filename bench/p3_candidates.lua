-- P3 candidate measurements for beta and reader hotspots.
package.path = "./?.lua;" .. package.path
local P = require("boot")
local R = require("runtime")
P.load_kernel(false); P.initialise()
local F = P.F
local function best(fn, rounds)
  local b
  for _ = 1, rounds do local t = os.clock(); fn(); local d = os.clock() - t; if not b or d < b then b = d end end
  return b
end
local atom = R.intern("X")
local value = R.intern("Y")
local term = R.cons(R.intern("lambda"), R.cons(atom, R.cons(value, R.NIL)))
local beta = F["shen.beta"]
local source = "(foo 1 [2 3] (bar baz))"
local reader = F["read-from-string"]
local beta_time = best(function()
  local x
  for i = 1, 100000 do x = beta(atom, value, term) end
  assert(x == term)
end, 3)
local reader_time = best(function()
  local x
  for i = 1, 10000 do x = reader(source) end
  assert(R.is_cons(x))
end, 3)
print(string.format("beta 100k %.6fs reader 10k %.6fs", beta_time, reader_time))
