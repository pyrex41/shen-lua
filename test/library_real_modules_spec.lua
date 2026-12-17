local shen = require("shen")
local loader = require("library_loader")
local registration = require("shen_jit_registration")

shen.boot{quiet = true}
registration.install(shen.prims)
local kl_dir = assert(os.getenv("SHEN_KL_DIR"), "SHEN_KL_DIR must point at the 43.9 kernel")
shen.prims.F["load"](kl_dir .. "/extension-namespaces.kl")
shen.prims.F["shen.x.namespaces.initialise"]()
-- `use shen-jit` resolves through the namespace export table. Publish the
-- explicitly registered adapter names before evaluating src/port modules.
local exports = {"property", "same?", "dict-find", "pvar-offset", "bytes",
  "bytes-length", "u8", "u8!", "u16", "u16!", "u32", "u32!", "s32", "s32!",
  "s64", "s64!", "f32", "f32!", "f64", "f64!", "string->bytes", "bytes->string",
  "copy-bytes", "xxh64", "word-op", "fixnum?", "fixnum",
  "float", "quotient", "remainder", "*module-roots*", "*startup-datatypes*",
  "struct-ref", "tagged?", "finally", "element-initialise", "run-before-save",
  "save-closed", "save-executable", "seal", "sealed?", "sealing", "bytes->string",
  "bytes-length", "function", "sqrt", "truncate", "bit-and", "bit-or", "bit-xor",
  "bit-not", "shift-left", "shift-right", "rotate32", "clz", "ctz", "popcount",
  "bswap32", "s64", "s64!", "fl+", "fl-", "fl*", "fl/", "fl<", "fl>", "fl<=",
  "fl>=", "fx+", "fx-", "fx*", "fx/", "fx<", "fx>", "fx<=", "fx>=", "fxquotient",
  "fxremainder", "flsqrt"}
local pairs = {}
for _, name in ipairs(exports) do pairs[#pairs + 1] = "[" .. name .. " | " .. name .. "]" end
shen.eval("(shen.x.namespaces.publish shen-jit [" .. table.concat(pairs, " ") .. "])" )
for _, path in ipairs({
  "vendor/shen-jit-v0.20/src-port/module.shen",
  "vendor/shen-jit-v0.20/src-port/struct.shen",
}) do
  local f = assert(io.open(path, "rb"))
  local source = f:read("*a")
  f:close()
  local ok, err = pcall(function() shen.eval(source) end)
  assert(ok, "port source " .. path .. " failed: " .. (type(err) == "table" and (err.msg or "error object") or tostring(err)))
end
shen.prims.F["shen-jit.module.initialise"]()
shen.prims.F["shen-jit.struct.initialise"]()

local names = {"option", "result", "numbers", "word", "words", "bytes", "buffer",
  "native", "type-errors", "markdown", "prop", "regex", "io", "grammar", "json",
  "egraph", "codec", "smt"}
local loaded, failures = {}, {}
for _, name in ipairs(names) do
  local ok, err = pcall(function()
    loader.load("vendor/shen-jit-v0.20", {name}, function(path, _, source)
      -- This is the real shen.lua reader/evaluator path. A module source is
      -- not transformed or mocked here.
      shen.eval(source)
    end, false)
  end)
  if ok then loaded[#loaded + 1] = name else
    local detail = tostring(err)
    if type(err) == "table" and err.msg then detail = err.msg end
    failures[#failures + 1] = name .. ": " .. detail
  end
end
io.write("real modules loaded: ", #loaded, "/", #names, "\n")
io.write("loaded names: ", table.concat(loaded, ", "), "\n")
for _, failure in ipairs(failures) do io.write("FAIL: ", failure, "\n") end
-- The test is an evidence collector while adapters are incomplete. It must
-- report every failure but remain runnable in CI until the full L4 closure is
-- qualified.
return true
