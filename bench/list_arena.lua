-- Compare the existing single-cell constructor with the bulk list builder.
-- This is a substrate benchmark. It does not claim a Shen application gain.
local E = require("prolog_engine")
local n, rounds = tonumber(arg[1]) or 100000, tonumber(arg[2]) or 10
local items = {}
for i = 1, n do items[i] = i end
local function check(v)
  local count, sum = 0, 0
  while E.is_cons(v) do count = count + 1; sum = sum + E.car(v); v = E.cdr(v) end
  assert(count == n and sum == n * (n + 1) / 2)
end
local function singles()
  local tail = 0
  for i = n, 1, -1 do tail = E.cons(i, tail) end
  check(tail)
end
local function bulk() check(E.cons_list(items, 0)) end
local function measure(f)
  collectgarbage(); local t = os.clock()
  for _ = 1, rounds do f() end
  return (os.clock() - t) * 1e6 / rounds
end
print(("n=%d rounds=%d single_us=%.2f bulk_us=%.2f"):format(n, rounds, measure(singles), measure(bulk)))
