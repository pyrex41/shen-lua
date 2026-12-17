package.path = "./?.lua;" .. package.path

if os.getenv("SHEN_COMPOSE_READER") ~= "1" then
  print("compose reader: skipped (set SHEN_COMPOSE_READER=1)")
  return
end

local shen = require("shen")
shen.boot { quiet = true }
local P = shen.prims
if shen.call("version") ~= "43.9" then
  print("compose reader: skipped (kernel is not 43.9)")
  return
end

local R = shen.runtime
local read = P.F["read-from-string"]
local raw = P.F["read-from-string-unprocessed"]
assert(type(read) == "function" and type(raw) == "function")
local value = read("[1 2]")
assert(R.to_str(value) == "((cons 1 (cons 2 ())))", R.to_str(value))
assert(type(raw("foo")) == "table")
assert(R.to_str(P.F["shen.str->bytes"]("abc")) == "(97 98 99)")

-- The wrapper is a compiled direct call, not a generic F lookup.
assert(string.dump(read):find("LUA_READER_READ_FROM_STRING", 1, true))

-- Non-string inputs remain on the captured native path, preserving identity.
local ok, err = pcall(read, {})
assert(not ok and err ~= nil)
local ok2, err2 = pcall(P.F["read-from-string"], {})
assert(not ok2 and tostring(err2) == tostring(err))

print("compose reader: 6 pass, 0 fail")
