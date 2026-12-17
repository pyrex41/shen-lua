-- Measure the Shen list workload that regressed against shen-jit.
-- Run with SHEN_TRMC=on and SHEN_TRMC=off in separate processes.
local S = require("shen")
local R = require("runtime")
S.boot{quiet = true}
S.eval([[
(define pbuild N A -> (if (= N 0) A (pbuild (- N 1) (cons N A))))
(define pappend X Y -> (if (= X []) Y (cons (hd X) (pappend (tl X) Y))))
(define prev X -> (if (= X []) [] (pappend (prev (tl X)) (cons (hd X) []))))
]])

local n, rounds = tonumber(arg[1]) or 100, tonumber(arg[2]) or 5
local function run()
  return S.eval("(prev (pbuild " .. n .. " []))")
end
local function length(v)
  local count = 0
  while R.is_cons(v) do count = count + 1; v = v[2] end
  assert(v == R.NIL and count == n, "nrev output is not a proper list")
  return count
end

local first = run()
assert(length(first) == n)
local before = collectgarbage("count")
local t0 = os.clock()
for _ = 1, rounds do assert(length(run()) == n) end
local us = (os.clock() - t0) * 1e6 / rounds
local after = collectgarbage("count")
print(("n=%d rounds=%d trmc=%s us=%.2f heap_delta_kb=%.2f"):format(
  n, rounds, os.getenv("SHEN_TRMC") == "off" and "off" or "on", us, after - before))
