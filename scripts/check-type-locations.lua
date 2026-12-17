local diagnostics = require("type_locations")
local shen = require("shen")
local P = shen.prims
local counts = assert(require("typecheck_native").dispatch_counts)
local before = counts.hook
local hook = "shen.*type-failure-hook*"
local path = "test/fixtures/type-error-location.shen"
local original = P.F["shen.typecheck"]
local checks = {"shen.*tc*", hook, "shen-jit.module.*checking-file*",
                "shen-jit.module.*type-failure*", "shen-jit.module.*failure-goals*",
                "*checking-file*"}
local saved = {}
for _, key in ipairs(checks) do saved[key] = P.GLOBALS[key] end
local function restored()
  for _, key in ipairs(checks) do assert(P.GLOBALS[key] == saved[key], key) end
  assert(P.F["shen.typecheck"] == original)
  assert(counts.fallback == 0)
end
local value, err, where = diagnostics.load(path)
assert(not value and err.msg:find("type error in rule 1 of location-bad", 1, true))
assert(where and where:find("@ " .. path .. ":3:50 [51,52)", 1, true), where)
assert(counts.hook > before)
restored()
local called = 0
local function user_hook(_) called = called + 1 end
P.GLOBALS[hook] = user_hook
local _, failure, other = diagnostics.load(path)
assert(failure and not other and called > 0 and P.GLOBALS[hook] == user_hook)
P.GLOBALS[hook] = saved[hook]
restored()
local _, missing, stale = diagnostics.load("test/fixtures/absent-location-file.shen")
assert(missing and not stale)
restored()
print(where)
print("diagnostic KL dispatch", counts.hook-before, "fallback", counts.fallback)
