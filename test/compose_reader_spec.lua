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

-- The wrapper is a compiled direct call, not a generic F lookup.
assert(string.dump(read):find("LUA_READER_READ_FROM_STRING", 1, true))

-- Non-string inputs remain on the captured native path, preserving identity.
local ok, err = pcall(read, {})
assert(not ok and err ~= nil)
local function error_text(e)
  local ok3, text = pcall(P.F["error-to-string"], e)
  return ok3 and text or tostring(e)
end
assert(error_text(err):find("error:", 1, true))

print("compose reader: 5 pass, 0 fail")
