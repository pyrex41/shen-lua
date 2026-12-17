-- Source-bound type errors through the normal shen-jit module APIs.
local shen = require("shen")
local R = shen.runtime
local P = shen.prims
local load_libraries = require("shen_jit_libraries")

load_libraries({"type-errors"})
-- Re-run the module initializer after the library loader has published the
-- namespace. This establishes its private checking context in the host.
P.F["shen-jit.module.initialise"]()

local source = "test/fixtures/type-error-location.shen"
local text = assert(io.open(source, "rb")):read("*a")
local form = P.F["hd"](P.F["read-from-string"](text))
local checking_key = "shen-jit.module.*checking-file*"
local previous = P.GLOBALS[checking_key]
P.GLOBALS[checking_key] = source

local ok, err = pcall(function()
  P.F["shen-jit.module.watched"](form,
    R.cons(R.intern("protect"), R.cons(R.intern("A"), R.NIL)))
end)
assert(not ok, "bad definition unexpectedly typechecked")

local message = type(err) == "table" and err.msg or tostring(err)
local retained = P.GLOBALS["shen-jit.module.*type-failure*"]
local located = P.F["type-errors.where"](retained)
assert(type(located) == "string" and located:find("@ " .. source .. ":1", 1, true),
  "type-errors.where did not resolve the source line: " .. tostring(located))
assert(P.F["shen-jit.module.report-uncaught"](message) == true,
  "report-uncaught did not classify the type failure")
P.GLOBALS[checking_key] = previous

local hook = P.GLOBALS["shen.*type-failure-hook*"]
assert(hook == nil or hook == false, "type-failure hook leaked")
print("type-error location: " .. source .. ":1 and hook-clean")
