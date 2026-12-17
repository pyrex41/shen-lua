-- Focused P2 benchmark for the opt-in trap-error factory.
--   SHEN_TRAP_FACTORY=off|on luajit bench/trap_factory.lua [rounds]
package.path = "./?.lua;" .. package.path
local P = require("boot")
local R = require("runtime")
P.load_kernel(false)
P.initialise()
local F = P.F
local rounds = tonumber(arg and arg[1]) or 3
P.eval(R.read_all("(defun p2-trap (N) (trap-error (hd (cons N ())) (lambda E 0)))")[1])
local function run()
  local t = os.clock()
  local x = 0
  for i = 1, 1000000 do x = x + F["p2-trap"](i) end
  return os.clock() - t, x
end
local best
for i = 1, rounds do
  local dt, x = run()
  assert(x == 500000500000, x)
  if not best or dt < best then best = dt end
  print(string.format("round %d %.6fs", i, dt))
end
print(string.format("SHEN_TRAP_FACTORY=%s best %.6fs", os.getenv("SHEN_TRAP_FACTORY") or "off", best))
