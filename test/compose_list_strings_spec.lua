package.path = "./?.lua;" .. package.path

if os.getenv("SHEN_COMPOSE_LIST_STRINGS") ~= "1" then
  print("compose list/string: skipped (set SHEN_COMPOSE_LIST_STRINGS=1)")
  return
end

local shen = require("shen")
shen.boot { quiet = true }
local P, R = shen.prims, shen.runtime
assert(shen.call("version") == "43.9")
local N = R.NIL
local function list(...)
  local a, out = {...}, N
  for i = #a, 1, -1 do out = R.cons(a[i], out) end
  return out
end
local function eq(a, b) assert(P.equal(a, b), R.to_str(a) .. " ~= " .. R.to_str(b)) end

-- Differential semantic vectors: the direct helpers must agree with the
-- corresponding kernel-visible primitives, including higher-order calls.
eq(P.F["lua.list-append"](list(1, 2), list(3)), list(1, 2, 3))
eq(P.F["lua.list-map"](function(x) return x * 2 end, list(1, 2, 3)), list(2, 4, 6))
assert(P.F["lua.list-map"](function(x) return x end, N) == N)
assert(P.F["lua.string-proc-nl"]("a~%b") == "a\nb")
eq(P.F["lua.string-str-to-bytes"]("aü"), list(97, 252))
assert(P.F["lua.list-hash"]("abc", 97) == P.F["hash"]("abc", 97))

-- Partial application remains a public Shen contract even though saturated
-- calls lower directly.
local partial = P.PARTIAL(P.F["lua.list-append"], 2, { list(1) })
eq(partial(list(2)), list(1, 2))
print("compose list/string: 8 pass, 0 fail")
