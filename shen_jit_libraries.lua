local shen = require("shen")
local loader = require("library_loader")
local registration = require("shen_jit_registration")

shen.boot{quiet = true}
registration.install(shen.prims)
assert(shen.eval("(version)") == "43.9", "library integration requires kernel 43.9")
local kl_dir = os.getenv("SHEN_KL_DIR") or "klambda/43.9"
shen.prims.F["load"](kl_dir .. "/extension-namespaces.kl")
shen.prims.F["shen.x.namespaces.initialise"]()
-- `use shen-jit` resolves through the namespace export table. Publish the
-- explicitly registered adapter names before evaluating src/port modules.
local exports = {"parse-integer", "integer-text", "property", "same?", "dict-find", "pvar-offset", "bytes?", "bytes",
  "bytes-length", "u8", "u8!", "u16", "u16!", "u32", "u32!", "s32", "s32!",
  "s64", "s64!", "f32", "f32!", "f64", "f64!", "string->bytes", "bytes->string",
  "copy-bytes", "xxh64", "word-op", "fixnum?", "fixnum",
  "float", "quotient", "remainder", "*module-roots*", "*startup-datatypes*",
  "struct-ref", "tagged?", "finally", "element-initialise", "run-before-save",
  "save-closed", "save-executable", "seal", "sealed?", "sealing", "bytes->string",
  "bytes-length", "function", "sqrt", "truncate", "pointer?", "pointer-address", "guard", "builder?",
  "bytes.constant?", "before-save",
  "string->bytes", "tagged?", "sealed?", "seal", "finally",
  "define-native", "const", "word", "vector", "splat", "v=", "v128", "vmask", "!=", "vand", "vor",
  "bytes.class", "bytes.class-not", "bytes.find", "bytes.span", "bytes.span-back",
  "bytes.lower!", "bytes.lower", "bytes->string", "bytes.hex", "bytes.unhex!", "bytes.decimal",
  "unprepared",
  "annotated", "*checked*", "arity",
  "bit-and", "bit-or", "bit-xor",
  "bit-not", "shift-left", "shift-right", "rotate32", "clz", "ctz", "popcount",
  "bswap32", "s64", "s64!"}
local pairs = {}
for _, name in ipairs(exports) do pairs[#pairs + 1] = "[" .. name .. " | " .. (shen.prims.F["shen-jit."..name] and "shen-jit."..name or name) .. "]" end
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

local seen_sources = {}
local function with_private_names(names, f)
  local P, R = shen.prims, shen.runtime
  local pv = P.GLOBALS["*property-vector*"]
  local key, prop = R.intern("shen"), R.intern("shen.external-symbols")
  local old = P.F["get"](key, prop, pv)
  local filtered = old
  for _, name in ipairs(names) do filtered = P.F["remove"](R.intern(name), filtered) end
  P.F["put"](key, prop, filtered, pv)
  local ok, err = pcall(f)
  P.F["put"](key, prop, old, pv)
  if not ok then error(err, 0) end
end
local function load(names)
  return loader.load("vendor/shen-jit-v0.20", names, function(path, module, source, checked)
      local name = module.name
      if not seen_sources[path] then
        shen.eval(checked and "(tc +)" or "(tc -)")
        -- 43.9 captures the rule parameter N inside (protect N) here.
        -- Use a fresh gensym prefix so the skip expression remains data.
        if name == "grammar" and path:match("/grammar%.shen$") then
          local n
          source, n = source:gsub("Count %(gensym %(protect N%)%)", "Count (gensym (protect SkipCount))")
          assert(n == 1, "grammar skip-bytes source changed")
        end
        local function evaluate_source()
          if name == "bytes" then
            -- Keep every ordinary Shen definition. Only nested define-native
            -- forms are removed because their registered byte_scans helpers
            -- provide the equivalent portable implementation.
            local R, F = shen.runtime, shen.prims.F
            local forms = F["read-from-string"](source)
            local replaced = {}
            while R.is_cons(forms) do
              local form = forms[1]
              if R.is_cons(form) and form[1] == R.intern("shen-jit.native.define") then
                local target = form[2][1].name
                assert(F[target] and not replaced[target], "missing or duplicate native replacement " .. target)
                replaced[target] = true
              else
                F.eval(form)
              end
              forms = forms[2]
            end
            for _, n in ipairs({"find","span","span-back","lower!","hex","unhex!","decimal"}) do
              assert(replaced["bytes."..n], "missing bytes native " .. n)
            end
          else
            local reader = require("port.library_reader")
            reader.eval(reader.adapt(source))
          end
        end
        if name == "words" or name == "markdown" or name == "regex" then
          local private = name == "words" and {"count"} or (name == "regex" and {"find"} or {"trim", "find", "drop"})
          with_private_names(private, evaluate_source)
        elseif name == "egraph" then
          with_private_names({"find"}, evaluate_source)
        else
          evaluate_source()
        end
      end
      if not seen_sources[path] and module.sources[#module.sources].path == path:sub(#module.root + 2) then
        require("port.library_numbers").module(shen.prims, name)
      end
      seen_sources[path] = true
  end)
end

return function(names)
  local old = shen.prims.GLOBALS["shen.*tc*"]
  local ok, value = pcall(load, names)
  shen.prims.GLOBALS["shen.*tc*"] = old
  if not ok then error(type(value) == "table" and value.msg or value, 0) end
  return value
end
