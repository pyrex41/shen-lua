package.path = "./?.lua;" .. package.path

local shen = require("shen")
shen.boot { quiet = true }
local P = shen.prims
local R = shen.runtime
local calls = 0
P.defdirect("lua.direct-test", 1, function(x)
  calls = calls + 1
  return x + 1
end, "LUA_DIRECT_TEST")
P.defdirect("lua.direct-two", 2, function(x, y) return x + y end, "LUA_DIRECT_TWO")

local forms = R.read_all("(defun direct-test (X) (lua.direct-test X))")
assert(P.eval(forms[1]))
assert(P.F["direct-test"](4) == 5)
assert(calls == 1)

-- FASL recording must capture the compiled chunk containing the direct helper
-- import, so replay does not fall back to an F-table call.
local rec = { n = 0, in_chunk = false }
P.FASL_REC = rec
local fasl_form = R.read_all("(defun direct-fasl (X) (lua.direct-test X))")[1]
assert(P.eval(fasl_form))
P.FASL_REC = nil
local saw_chunk = false
for i = 1, rec.n do
  if rec[i].k == "c" and rec[i].dump then saw_chunk = true end
end
assert(saw_chunk)
P.F["direct-fasl"] = nil
for i = 1, rec.n do
  if rec[i].k == "c" and rec[i].dump then
    P.load_chunk(rec[i].dump, "direct-fasl-replay")()
    break
  end
end
assert(P.F["direct-fasl"](6) == 7)

-- Higher-order and partial application still use the public F entry. The
-- direct path is selected only for saturated compiled calls.
local curried = P.F["lua.direct-test"]
assert(P.APP(curried, 2) == 3)
local partial = P.PARTIAL(P.F["lua.direct-two"], 2, { 3 })
assert(partial(4) == 7)

P.F["lua.direct-test"] = function(_) return -1 end
assert(P.F["direct-test"](4) == 5)
assert(calls == 4)
assert(P.eval(R.read_all("(lua.direct-test 8)")[1]) == 9)
assert(calls == 5)

assert(not pcall(P.defdirect, "lua.collision", 1, function(x) return x end, "LUA_DIRECT_TEST"))
assert(P.F["lua.collision"] == nil)
assert(not pcall(P.defdirect, "lua.overwrite", 1, function(x) return x end, "ADD"))
assert(P.F["lua.overwrite"] == nil)
local captured = P.F["direct-test"]
P.eval(R.read_all("(defun direct-test (X) (+ X 10))")[1])
assert(P.F["direct-test"](5) == 15 and captured(5) == 6)
io.stdout:write("direct primitive spec: ok\n")
