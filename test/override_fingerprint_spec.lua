-- Registration and differential smoke coverage for every prims.lua install().
local here = arg[0]:gsub("test/[^/]*$", "")
if here == "" then here = "./" end
package.path = here .. "?.lua;" .. package.path
local R = require("runtime")
local P = require("boot")
local unpack = table.unpack or unpack
P.load_kernel(false)
P.initialise()

local n, fail = 0, 0
local function check(ok, msg)
  n = n + 1
  if not ok then fail = fail + 1; io.write("FAIL: " .. msg .. "\n") end
end

local ov = assert(P.NATIVE_OVERRIDES, "override registry")
local registered = 0
for name, e in pairs(ov) do
  registered = registered + 1
  check(P.F[name] == e.native, name .. " native dispatch is registered")
  check(e.arity == P.FA[e.native], name .. " native arity is registered")
end
check(registered >= 90, "all host installs are registered (found " .. registered .. ")")

-- These pure operations have no global or stream state. Compare the native
-- entry against the kernel entry over boundary-shaped values and malformed
-- inputs. Errors are part of the observable result.
local NIL = R.NIL
local vals = { NIL, false, true, 0, 1, -1, 2^53 - 1, "", "shen", R.cons(1, R.cons(2, NIL)) }
local cases = {
  ["length"] = {{R.cons(1, R.cons(2, NIL))}, {NIL}, {{1, 2}}},
  ["reverse"] = {{R.cons(1, R.cons(2, NIL))}, {NIL}},
  ["empty?"] = {{NIL}, {false}, {"x"}},
  ["integer?"] = {{0}, {2^53 - 1}, {"x"}},
  ["symbol?"] = {{R.intern("x")}, {"x"}, {NIL}},
  ["hash"] = {{"x", 17}, {R.intern("x"), 17}, {0, 1}},
}
local function result(f, args)
  local ok, x = pcall(f, unpack(args))
  if ok then return true, x end
  return false, tostring(x)
end
local function equal(a, b)
  if type(a) ~= type(b) then return false end
  if R.is_cons(a) and R.is_cons(b) then return equal(a[1], b[1]) and equal(a[2], b[2]) end
  return a == b
end
for name, rows in pairs(cases) do
  local e = ov[name]
  if e and e.original then
    for _, args in ipairs(rows) do
      local ok1, a = result(e.original, args)
      local ok2, b = result(e.native, args)
      check(ok1 == ok2 and (not ok1 or equal(a, b)), name .. " differential case")
    end
  end
end

io.write(string.format("override_fingerprint_spec: %d checks, %d failures\n", n, fail))
os.exit(fail == 0 and 0 or 1)
