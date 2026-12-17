-- Registration and differential smoke coverage for every prims.lua install().
local here = arg[0]:gsub("test/[^/]*$", "")
if here == "" then here = "./" end
package.path = here .. "?.lua;" .. package.path
local R = require("runtime")
local P = require("boot")
local unpack = table.unpack or unpack
local TN = require("typecheck_native")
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

-- The checked-in manifest is a review baseline.  A changed kernel body,
-- override set or dependency fingerprint changes this exact text and fails
-- until the corresponding review updates the baseline deliberately.
if rawget(_G, "jit") then
  local version = require("kernels").select()
  local function slurp(path)
    local f = assert(io.open(path, "r")); local s = f:read("*a"); f:close(); return s
  end
  local root_abs = here:sub(1, 1) == "/" and here or ((os.getenv("PWD") or ".") .. "/" .. here)
  -- Optional libcrypto entries vary by host. Exercise their live bindings
  -- above, then compare the portable manifest with all FASL wrappers active.
  local path = root_abs .. "scripts/override-fingerprints.lua"
  local cmd = "SHEN_X_SHA256=pure SHEN_FASL=on SHEN_KERNEL=" .. version
    .. " luajit '" .. path:gsub("'", "'\\''") .. "'"
  local h = assert(io.popen(cmd, "r")); assert(h:read("*l"):match("^overrides=%d+ fingerprint="))
  local generated = h:read("*a") or ""; assert(h:close())
  local baseline = slurp(root_abs .. "test/fixtures/override-manifest-" .. version .. ".txt")
  if generated ~= baseline then
    local function missing(left, right, label)
      for line in left:gmatch("[^\n]+") do
        if not right:find(line .. "\n", 1, true) then print(label, line) end
      end
    end
    missing(generated, baseline, "unexpected")
    missing(baseline, generated, "missing")
  end
  check(generated == baseline, "override manifest matches committed " .. version .. " baseline")
end

-- These pure operations have no global or stream state. Compare the native
-- entry against the kernel entry over boundary-shaped values and malformed
-- inputs. Errors are part of the observable result.
local NIL = R.NIL
local cases = {
  ["length"] = {{R.cons(1, R.cons(2, NIL))}, {NIL}, {{1, 2}}},
  ["reverse"] = {{R.cons(1, R.cons(2, NIL))}, {NIL}},
  ["empty?"] = {{NIL}, {false}, {"x"}},
  ["integer?"] = {{0}, {2^53 - 1}, {"x"}},
  ["symbol?"] = {{R.intern("x")}, {"x"}, {NIL}},
  ["hash"] = {{"x", 17}, {R.intern("x"), 17}, {0, 1}},
  ["head"] = {{R.cons(1, R.cons(2, NIL))}, {NIL}, {R.cons("x", 3)}},
  ["tail"] = {{R.cons(1, R.cons(2, NIL))}, {NIL}, {R.cons("x", 3)}},
  ["concat"] = {{"x", "y"}, {"", "shen"}},
  ["nth"] = {{1, R.cons("a", R.cons("b", NIL))}, {0, NIL}, {-1, NIL}},
  ["sum"] = {{R.cons(1, R.cons(2, NIL))}, {NIL}},
  ["explode"] = {{""}, {"shen"}, {"\195\169"}},
  ["shen.string->bytes"] = {{""}, {"shen"}, {"\195\169"}},
  ["shen.str->bytes"] = {{""}, {"shen"}, {"\195\169"}},
  ["append"] = {{R.cons(1, NIL), R.cons(2, NIL)}, {NIL, "tail"}},
  ["=="] = {{0/0, 0/0}, {-0.0, 0.0}, {2^53 - 1, 2^53}},
}
local tuple = P.F["@p"](3, 5)
local vector = P.F.vector(2)
local id = function(x) return x end
local list = R.cons(3, R.cons(5, NIL))
for _, name in ipairs({"boolean?", "symbol?", "integer?", "variable?", "tuple?", "vector?", "empty?"}) do
  cases[name] = {}
  for _, x in ipairs({NIL, false, true, 0/0, -0.0, 2^53-1, 2^53, "é", R.intern("X"),
                      R.intern("bar!"), tuple, vector, id, list, R.cons(2, 1)}) do
    -- KL magless never terminates on NaN. Exercise NaN through equality instead.
    if name ~= "integer?" or x == x then table.insert(cases[name], {x}) end
  end
end
cases.fst, cases.snd = {{tuple}}, {{tuple}}
cases.map = {{id, list}, {id, NIL}}
cases["element?"] = {{5, list}, {1, list}}
cases.difference = {{list, list}, {list, NIL}}
cases.intersection = {{list, list}, {list, NIL}}
cases.union = {{list, list}, {list, NIL}}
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

-- Reader residue must retain the original list tail object.  This identity is
-- consumed by source-position and reader error handling.
do
  local e = ov["shen.<s-exprs>"]
  if e and e.original then
    local function bytes(s)
      local out = NIL
      for i = #s, 1, -1 do out = R.cons(s:byte(i), out) end
      return out
    end
    -- The unmatched ')' leaves a nonempty tail. Checking the global
    -- residue or an exhausted list would miss an implementation that copied it.
    local input = bytes("a)b")
    local native_forms = e.native(input)
    local original_forms = e.original(input)
    check(rawequal(native_forms[1], input[2]), "native parser returns the exact unconsumed tail")
    check(rawequal(original_forms[1], input[2]), "kernel parser returns the exact unconsumed tail")
    check(equal(native_forms, original_forms), "native reader forms match kernel forms")
  end
end

-- Every captured original is either covered above or has a documented reason
-- for exclusion. Stateful stream, dictionary, Prolog and compiler entry
-- points require protocol-specific fixtures and are covered by their focused
-- suites instead of a generic value generator.
local excluded = {
  ["get"]="dictionary protocol", ["put"]="dictionary protocol", ["unput"]="dictionary protocol",
  ["arity"]="lambda/property state", ["pr"]="output stream", ["read-file"]="filesystem",
  ["read-file-as-bytelist"]="filesystem", ["read-file-as-string"]="filesystem",
  ["shen.my-read-byte"]="input stream", ["shen.lambda-entry"]="lambda table",
  ["shen.deref"]="Prolog vector", ["shen.lazyderef"]="Prolog vector",
  ["shen.newpv"]="Prolog vector", ["shen.gc"]="Prolog vector", ["shen.bind!"]="Prolog vector",
  ["shen.bindv"]="Prolog vector", ["shen.unwind"]="Prolog vector", ["shen.lzy="]="Prolog vector",
  ["shen.lzy=!"]="Prolog vector", ["shen.occurs-check?"]="Prolog vector",
  ["shen.incinfs"]="inference counter", ["fail"]="exception state",
  ["shen.parse-failure"]="exception state", ["shen.parse-failure?"]="exception state",
  ["fn"]="lambda table", ["shen.assoc->"]="list protocol", ["assoc"]="improper-list errors",
  ["element?"]="improper-list errors", ["map"]="higher-order callback", ["shen.map-h"]="higher-order callback",
  ["shen.walk"]="higher-order callback", ["difference"]="list protocol", ["union"]="list protocol",
  ["intersection"]="list protocol", ["occurrences"]="list protocol", ["subst"]="list protocol",
  ["mapcan"]="higher-order callback", ["shen.rep-X"]="recursive tree protocol",
  ["vector"]="vector protocol", ["vector->"]="vector protocol", ["<-vector"]="vector protocol",
  ["string->symbol"]="symbol interning", ["not"]="boolean protocol", ["thaw"]="continuation protocol",
  ["shen.parameters"]="global parameter state", ["set"]="boot FASL recorder wrapper",
  ["shen.cons-form"]="reader protocol", ["limit"]="vector protocol", ["shen.<-out"]="output stream",
  ["shen.analyse-symbol?"]="reader protocol", ["shen.length-h"]="list protocol", ["shen.<s-exprs>"]="reader protocol",
  ["shen.mod"]="numeric boundary protocol", ["shen.compile-prolog"]="compiler state",
  ["shen.process-synonyms"]="boot FASL recorder wrapper", ["vector?"]="vector protocol",
  ["shen.+string?"]="string protocol", ["shen.record-macro"]="boot FASL recorder wrapper",
  ["shen.pvar?"]="Prolog vector", ["shen.ccons?"]="reader protocol", ["shen.unlocked?"]="Prolog state",
  ["declare"]="boot FASL recorder wrapper", ["gensym"]="global gensym state",
  ["shen.unprotect"]="structured value protocol", ["shen.find-free-vars"]="compiler tree protocol",
  ["shen.in->"]="input stream", ["shen.comb"]="compiler tree protocol", ["shen.hds=?"]="structured value protocol",
  ["shen.alphanums?"]="reader protocol", ["shen.analyse-variable?"]="reader protocol",
  ["shen.proc-nl"]="reader protocol", ["@s"]="string protocol", ["shen.<singleline>"]="reader protocol",
  ["shen.<multiline>"]="reader protocol", ["shen.<strcontents>"]="reader protocol",
  ["shen.<alphanums>"]="reader protocol", ["shen.byte->digit"]="reader protocol",
  ["bound?"]="Prolog state", ["shen.digit?"]="reader protocol", ["shen.uppercase?"]="reader protocol",
  ["shen.lowercase?"]="reader protocol", ["shen.misc?"]="reader protocol", ["shen.alpha?"]="reader protocol",
  ["shen.extract-vars"]="compiler tree protocol", ["boolean?"]="boolean protocol",
  ["shen.reverse-help"]="list protocol", ["shen.<whitespaces>"]="reader protocol",
  ["@p"]="tuple protocol", ["fst"]="tuple protocol", ["snd"]="tuple protocol",
  ["tuple?"]="tuple protocol", ["variable?"]="reader protocol", ["hdstr"]="string protocol",
}
for name, e in pairs(ov) do
  if e.original and not cases[name] then
    check(excluded[name] ~= nil, name .. " has a reasoned differential exclusion")
  end
end

-- F1 drift guard.  The 43.5 dict-index change must agree with native get/put
-- on a size-one dictionary.  43.4 intentionally has no dict-index defun.
do
  local f = assert(io.open(P.KLDIR .. "dict.kl", "r"))
  local defs = TN.defuns_of(f:read("*a")); f:close()
  local fp = TN.fingerprint_in(defs, "shen.dict-index")
  local expected = P.KLDIR:find("43.4", 1, true) and "absent" or "dba9cba8fdf96f62"
  check(fp == expected, "dict-index fingerprint is pinned for the selected kernel")
  local d = P.F["shen.dict"](1)
  local key, prop, val = R.intern("f1-key"), R.intern("f1-prop"), "f1-value"
  if fp ~= "absent" then
    P.NATIVE_OVERRIDES.put.native(key, prop, val, d)
    local got = P.NATIVE_OVERRIDES.get.original(key, prop, d)
    check(got == val, "native put and kernel get share the dict-index bucket")
  else
    -- 43.4's one-bucket kernel rejects this deliberately adversarial hash
    -- value before the comparison.  The absence fingerprint is the guard for
    -- that pre-43.5 contract; its ordinary dictionary suite covers operation.
    check(P.F["shen.dict-index"] == nil, "legacy kernel does not install dict-index")
  end
end

-- F2 drift guard.  43.3+ registers stdlib signatures through the direct
-- declare-with-signature entry point.  `filter` proves that path reached the
-- native signature table during boot.
do
  local f = assert(io.open(P.KLDIR .. "types.kl", "r"))
  local defs = TN.defuns_of(f:read("*a")); f:close()
  check(TN.fingerprint_in(defs, "shen.declare-with-signature") == "65d4869c3c7e3972",
    "declare-with-signature fingerprint is pinned")
  if rawget(_G, "jit") then
    check(require("typecheck_native").NativeSig[R.intern("filter")] ~= nil,
      "direct stdlib signature registration reached NativeSig")
  else
    check(type(P.F["shen.declare-with-signature"]) == "function",
      "direct declare-with-signature entry is available under PUC Lua")
  end
end

io.write(string.format("override_fingerprint_spec: %d checks, %d failures\n", n, fail))
os.exit(fail == 0 and 0 or 1)
