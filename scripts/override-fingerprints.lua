-- Report the complete host-override surface.  This is intentionally based on
-- the registration table in prims.lua, so a newly added install() cannot be
-- missed by review.  The manifest is stable across runs and suitable for CI.
local P = require("boot")
local R = require("runtime")
local TN = require("typecheck_native")
P.load_kernel(false)
P.initialise()

-- Source ownership follows the ShenOSKernel module layout.  A missing source
-- or defun is reported as `absent`, making a kernel drift visible in review.
local SOURCE = {}
local function source(file, ...)
  for _, name in ipairs({...}) do SOURCE[name] = file end
end
source("dict", "shen.dict->", "shen.<-dict", "shen.dict-index")
source("reader", "shen.<singleline>", "shen.<multiline>", "shen.<s-exprs", "shen.cons-form",
  "shen.<strcontents>", "shen.<alphanums>", "shen.<whitespaces>", "read-file-as-string")
source("prolog", "shen.deref", "shen.lazyderef", "shen.newpv", "shen.gc", "shen.pvar?",
  "shen.bind!", "shen.bindv", "shen.unwind", "shen.incinfs", "shen.lzy=", "shen.lzy=!",
  "shen.occurs-check?")
source("sys", "hash", "pr", "variable?", "fail", "shen.parse-failure",
  "shen.parse-failure?", "element?", "assoc", "shen.assoc->", "append", "reverse",
  "shen.map-h", "map", "not", "boolean?", "empty?", "integer?", "thaw", "==", "symbol?",
  "shen.analyse-symbol?", "length", "shen.length-h", "explode", "shen.string->bytes",
  "shen.str->bytes", "concat", "nth", "sum", "head", "tail", "hdstr", "difference",
  "union", "intersection", "occurrences", "subst", "mapcan", "@p", "fst", "snd", "tuple?",
  "vector", "vector?", "<-vector", "vector->", "gensym", "@s", "bound?", "string->symbol",
  "shen.+string?", "shen.digit?", "shen.uppercase?", "shen.lowercase?", "shen.misc?",
  "shen.alpha?", "shen.analyse-variable?", "shen.alphanums?", "shen.hds=?", "shen.comb",
  "shen.in->", "shen.<-out", "shen.ccons?", "shen.parameters", "shen.extract-vars",
  "shen.find-free-vars", "shen.unprotect", "shen.rep-X")
source("sys", "get", "put", "unput")
source("declarations", "arity")
source("reader", "fn", "read-file", "read-file-as-bytelist", "read-file-as-string",
  "shen.my-read-byte", "shen.string->bytes", "shen.str->bytes")
source("declarations", "shen.lambda-entry")

local defs = {}
local files = {}
for _, file in pairs(SOURCE) do files[file] = true end
-- Search every vendored module as a fallback.  This catches functions that
-- moved between sys/reader/declarations across kernel releases.
for _, file in ipairs({"core", "declarations", "dict", "load", "macros", "prolog",
  "reader", "sequent", "sys", "t-star", "toplevel", "track", "types", "writer", "yacc"}) do
  files[file] = true
end
files.stlib = true
files["extension-features"] = true
files["extension-expand-dynamic"] = true
files["extension-programmable-pattern-matching"] = true
for file in pairs(files) do
  local path = P.KLDIR .. file .. ".kl"
  local f = io.open(path, "r")
  defs[file] = f and TN.defuns_of(f:read("*a")) or {}
  if f then f:close() end
end
local ordered_files = {}
for file in pairs(defs) do ordered_files[#ordered_files + 1] = file end
table.sort(ordered_files)

local names = {}
local EXCLUDED = {
  ["declare"] = "boot FASL recorder wrapper, no kernel defun",
  ["set"] = "boot FASL recorder wrapper, no kernel defun",
  ["shen.process-synonyms"] = "boot FASL recorder wrapper, no kernel defun",
  ["shen.record-macro"] = "boot FASL recorder wrapper, no kernel defun",
  ["shen.compile-prolog"] = "boot FASL recorder wrapper, no kernel defun",
  ["shen.x.sha256-octets-host"] = "optional host FFI primitive",
  ["shen.my-read-byte"] = "reader host stream primitive",
  ["set"] = "boot FASL recorder wrapper, no kernel defun",
}
for name, e in pairs(P.NATIVE_OVERRIDES or {}) do
  local file = SOURCE[name]
  local actual = file and TN.fingerprint_in(defs[file], name) or "absent"
  if actual == "absent" then
    for _, candidate in ipairs(ordered_files) do
      local candidate_defs = defs[candidate]
      if TN.fingerprint_in(candidate_defs, name) ~= "absent" then
        file, actual = candidate, TN.fingerprint_in(candidate_defs, name)
        break
      end
    end
  end
  local fp = actual
  local reason = (fp == "absent" and (EXCLUDED[name] or "native primitive has no KL body")) or ""
  names[#names + 1] = name .. "\t" .. tostring(e.arity) .. "\t"
    .. (e.original and "kernel" or "new") .. "\t" .. (file or "unmapped") .. "\t" .. fp
    .. (reason ~= "" and ("\texcluded=" .. reason) or "")
end
table.sort(names)
local h = 2166136261
for _, line in ipairs(names) do
  for i = 1, #line do
    h = (h * 16777619 + line:byte(i)) % 4294967296
  end
end
print(string.format("overrides=%d fingerprint=%08x", #names, h))
for _, line in ipairs(names) do print(line) end
for _, item in ipairs({{"dict", "shen.dict-index"}, {"dict", "shen.dict->"},
  {"dict", "shen.<-dict"}, {"types", "shen.declare-with-signature"}}) do
  local file, name = item[1], item[2]
  print("dependency\t" .. file .. "\t" .. name .. "\t" .. TN.fingerprint_in(defs[file], name))
end
