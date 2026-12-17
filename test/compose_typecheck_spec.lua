-- M7: composed work-through and input-h+ use one live typecheck boundary.
local shen = require("shen")
shen.boot { quiet = true }
local P, R = shen.prims, shen.runtime

if shen.call("version") ~= "43.9" then
  print("compose typecheck: skipped (kernel is not 43.9)")
  return
end

assert(P.F["lua.checked-typecheck"], "checked typecheck primitive is registered")
local native = require("typecheck_native")
local before = native.dispatch_counts.native + native.dispatch_counts.hook

local forms = P.F["read-from-string"]("1 : number")
local work_ok, work_err = pcall(P.F["shen.work-through"], forms)
if not work_ok then error("work-through: " .. R.to_str(work_err), 0) end

local after_work = native.dispatch_counts.native + native.dispatch_counts.hook
assert(after_work > before, "work-through bypassed the live typecheck boundary")

-- The hook-enabled path must remain a deliberate KL dispatch rather than
-- silently entering the native implementation.
local hook_before = native.dispatch_counts.hook
P.GLOBALS["shen.*type-failure-hook*"] = function(...) return R.NIL end
local hook_ok, hook_err = pcall(P.F["lua.checked-typecheck"], forms[1], forms[2][2])
P.GLOBALS["shen.*type-failure-hook*"] = false
assert(hook_ok, "hook-enabled checked typecheck failed: " .. R.to_str(hook_err))
assert(native.dispatch_counts.hook > hook_before,
       "hook-enabled check bypassed KL dispatch")

local before_input = native.dispatch_counts.native
local stream = P.F["open"]("test/fixtures/compose-input.shen", R.intern("in"))
local value = P.F["shen.input-h+"](R.intern("number"), stream)
P.F["close"](stream)
assert(value == 7, "input-h+ did not evaluate its checked form")

local after_input = native.dispatch_counts.native
assert(after_input > before_input, "input-h+ bypassed the live typecheck boundary")
print("compose typecheck: work-through/input-h+ routed through checked-typecheck")
