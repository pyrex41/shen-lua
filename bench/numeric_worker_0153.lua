-- numeric_worker_0153.lua : bounded-worker feasibility probe.
--
-- This intentionally does not install a compiler rewrite. It compares the
-- existing compiled Shen path with a guarded Lua worker and checks the two
-- semantic edges that a future rewrite must preserve. The direct worker is a
-- ceiling for this idea, not a production result.
--
--   luajit bench/numeric_worker_0153.lua

local shen = require("shen")
shen.boot{quiet = true}

local function eval(src)
  shen.eval(src)
end

eval([[ (define nw.fib N -> (if (< N 2) N (+ (nw.fib (- N 1)) (nw.fib (- N 2))))) ]])
eval([[ (define nw.sum N A -> (if (= N 0) A (nw.sum (- N 1) (+ A N)))) ]])
local fib_binding = shen.prims.F["nw.fib"]
local sum_binding = shen.prims.F["nw.sum"]

-- A worker may be entered only after validating every operand. Falling back to
-- the Shen function is required for redefinition and nonnumeric values.
local function guarded_fib(n)
  if shen.prims.F["nw.fib"] == fib_binding and type(n) == "number" and
     n == math.floor(n) and n >= 0 and n <= 40 then
    local function loop(x)
      if x < 2 then return x end
      return loop(x - 1) + loop(x - 2)
    end
    return loop(n)
  end
  return shen.call("nw.fib", n)
end

local function guarded_sum(n, a)
  if shen.prims.F["nw.sum"] == sum_binding and type(n) == "number" and
     type(a) == "number" and math.abs(a) <= 2147483647 and a == math.floor(a) and
     n == math.floor(n) and n >= 0 and n <= 65535 and a + n * (n + 1) / 2 <= 2147483647 then
    local x = a
    for i = n, 1, -1 do x = x + i end
    return x
  end
  return shen.call("nw.sum", n, a)
end

assert(guarded_fib(20) == shen.call("nw.fib", 20))
assert(guarded_sum(10000, 0) == shen.call("nw.sum", 10000, 0))
local ok_fib = pcall(guarded_fib, "20")
local ok_sum = pcall(guarded_sum, 10, "0")
assert(not ok_fib and not ok_sum)

local function median(xs)
  table.sort(xs)
  return xs[math.ceil(#xs / 2)]
end

local function time(f, expected)
  local samples = {}
  for r = 1, 7 do
    local t = os.clock()
    for _ = 1, 25 do assert(f() == expected) end
    samples[#samples + 1] = (os.clock() - t) * 1e6 / 25
  end
  return median(samples)
end

-- Time while both bindings still identify the compiled Shen definitions.
local fib_shen_us = time(function() return shen.call("nw.fib", 20) end, 6765)
local fib_guarded_us = time(function() return guarded_fib(20) end, 6765)
local sum_shen_us = time(function() return shen.call("nw.sum", 10000, 0) end, 50005000)
local sum_guarded_us = time(function() return guarded_sum(10000, 0) end, 50005000)

-- Redefinition must invalidate a specialized entry. This is the semantic
-- guard that a compiler worker cache must enforce.
eval([[ (define nw.fib N -> 99) ]])
eval([[ (define nw.sum N A -> 7) ]])
assert(shen.call("nw.fib", 20) == 99)
assert(shen.call("nw.sum", 10000, 0) == 7)
assert(guarded_fib(20) == 99)
assert(guarded_sum(10000, 0) == 7)

-- Report the ceiling and the post-redefinition guard separately. A future
-- opt-in worker can be accepted only if it retains these assertions and shows
-- a measured benefit on the real application workload.
print(("numeric-worker probe fib_shen_us=%.3f fib_guarded_us=%.3f sum_shen_us=%.3f sum_guarded_us=%.3f"):format(
  fib_shen_us, fib_guarded_us, sum_shen_us, sum_guarded_us))
print("numeric-worker probe: semantic guards passed, compiler rewrite deferred")
