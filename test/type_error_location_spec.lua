-- Opt-in source-bound type-error locator.  This deliberately exercises the
-- upstream shen-jit v0.20 type-errors library through the module bridge.
local P = require("boot")
local R = require("runtime")
local shen = require("shen")

shen.boot{quiet = true}
require("shen_jit_registration").install(P)

-- The upstream module source is written against Shen's namespace extension.
P.F["load"]("klambda/43.9/extension-namespaces.kl")
P.F["shen.x.namespaces.initialise"]()
local exports = {
  "property", "same?", "dict-find", "pvar-offset", "bytes", "bytes-length",
  "u8", "string->bytes", "bytes->string", "pvar-offset", "function",
  "finally", "element-initialise", "run-before-save", "save-closed",
  "save-executable", "seal", "sealed?", "sealing", "arity", "pointer?",
  "pointer-address", "guard", "builder?", "struct-ref", "tagged?",
  "unprepared", "annotated", "*checked*", "before-save", "bytes.constant?",
  "bytes.class", "bytes.class-not", "bytes.find", "bytes.span", "bytes.span-back",
  "bytes.lower!", "bytes.lower", "bytes.hex", "bytes.unhex!", "bytes.decimal",
  "*module-roots*", "*startup-datatypes*", "module", "use", "load", "path",
  "set-path", "loaded", "name", "requires", "requires-features", "sources",
  "extension", "tc+", "tc-", "*hush*", "*home-directory*", "*os*",
}
local namespace_pairs = {}
for _, name in ipairs(exports) do namespace_pairs[#namespace_pairs + 1] = "[" .. name .. " | " .. name .. "]" end
shen.eval("(shen.x.namespaces.publish shen-jit [" .. table.concat(namespace_pairs, " ") .. "])" )

for _, path in ipairs({
  "vendor/shen-jit-v0.20/src-port/struct.shen",
  "vendor/shen-jit-v0.20/src-port/module.shen",
}) do
  local source = assert(io.open(path, "rb")):read("*a")
  local loaded, load_err = pcall(function() shen.eval(source) end)
  local detail = type(load_err) == "table" and (load_err.msg or "error object") or tostring(load_err)
  assert(loaded, "port source failed: " .. path .. " " .. detail)
end
P.F["shen-jit.struct.initialise"]()
P.F["shen-jit.module.initialise"]()
P.F["systemf"](R.intern("shen-jit.module.watched"))
P.F["systemf"](R.intern("shen-jit.module.report-uncaught"))
for _, name in ipairs({"record-failure", "failure-source", "type-failure?", "failure-message"}) do
  P.F["systemf"](R.intern("shen-jit.module." .. name))
end

local previous = P.GLOBALS["*checking-file*"]
local source = "test/fixtures/type-error-location.shen"
P.GLOBALS["*checking-file*"] = source
local bad = '(define location-bad {number --> number} X -> (+ X "s"))'
local form = P.F["hd"](P.F["read-from-string"](bad))
local ok, err = pcall(function()
  P.F["shen-jit.module.watched"](form, R.cons(R.intern("protect"), R.cons(R.intern("A"), R.NIL)))
end)
-- The module bridge deliberately leaves the kernel's type error untouched.
assert(not ok, "bad definition unexpectedly typechecked")
assert(err ~= nil, "missing type error")
P.F["shen-jit.module.report-uncaught"](type(err) == "table" and err.msg or tostring(err))
P.GLOBALS["*checking-file*"] = previous

-- The bridge must clear its retained failure after reporting and never leave a
-- diagnostic hook installed for the next check.
local hook1 = P.GLOBALS["shen.*type-failure-hook*"]
local hook2 = P.GLOBALS["shen-jit.module.*type-failure-hook*"]
local hook3 = P.GLOBALS["*type-failure-hook*"]
local hook4 = P.GLOBALS["shen-jit.*type-failure-hook*"]
assert((hook1 == nil or hook1 == false) and (hook2 == nil or hook2 == false)
       and (hook3 == nil or hook3 == false) and (hook4 == nil or hook4 == false),
       "type-failure hook leaked after watched check")
assert(P.GLOBALS["*type-failure*"] == nil or P.GLOBALS["*type-failure*"] == R.NIL,
       "retained type failure was not cleared")
print("type-error location bridge: source=" .. source .. " hook-clean")
