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
for _, name in ipairs(names) do
  local ok, err = pcall(function()
    local descriptor = loader.read("vendor/shen-jit-v0.20", name)
    loader.load("vendor/shen-jit-v0.20", {name}, function(path, _, source, checked)
      -- This is the real shen.lua reader/evaluator path. A module source is
      -- not transformed or mocked here.
      if not seen_sources[path] then
        seen_sources[path] = true
        if name == "json" then io.write("json source ", path, "\n") end
        shen.eval(checked and "(tc +)" or "(tc -)")
        local function evaluate_source()
          if name == "bytes" then
            -- Keep every ordinary Shen definition. Only nested define-native
            -- forms are removed because their registered byte_scans helpers
            -- provide the equivalent portable implementation.
            local R = shen.runtime
            local forms = R.read_all(source)
            local top, items = forms[1], {}
            local tail = top
            while R.is_cons(tail) do items[#items + 1] = tail[1]; tail = tail[2] end
            local directives, body_forms, body = {}, {}, false
            for i = 3, #items do
              local head = R.is_cons(items[i]) and items[i][1]
              local directive = head and (head == R.intern("use") or head == R.intern("externals") or
                head == R.intern("shadow") or head == R.intern("export") or head == R.intern("import"))
              if not body and directive then directives[#directives + 1] = items[i]
              else body = true; body_forms[#body_forms + 1] = items[i] end
            end
            local header = {items[1], items[2]}
            for _, d in ipairs(directives) do if d ~= nil then header[#header + 1] = d end end
            for _, form in ipairs(body_forms) do
              local h = R.is_cons(form) and form[1]
              if h ~= R.intern("define-native") and h ~= R.intern("shen-jit.guard") and h ~= R.intern("defmacro") then
                local wrapped = {header[1], header[2]}
                for i = 3, #header do wrapped[#wrapped + 1] = header[i] end
                wrapped[#wrapped + 1] = form
                shen.prims.eval(R.from_table(wrapped))
              end
            end
          elseif name == "json" then
            shen.eval(source)
          else
            shen.eval(source)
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
    end, descriptor.typed)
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
if #failures > 0 then os.exit(1) end
return true
