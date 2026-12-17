-- Probe the optional THORN PR28 specialization without changing the default
-- shen-lua primitive table. Missing shen-jit operations are a hard DEFERRED.
local root = os.getenv("SHEN_THORN_ROOT")
local problem = arg[1]
if not root or not problem then
  io.stderr:write("usage: SHEN_THORN_ROOT=PR28_ROOT luajit bench/thorn/pr28_probe.lua PROBLEM spec|cache\n")
  os.exit(2)
end
local S = require("shen")
S.boot{quiet=true,hush_load=true}
-- Benchmark-only adapters for the bounded Schubert problem.
local P, R = S.prims, S.runtime
assert(arg[2] == "spec" or arg[2] == "cache")
P.defprim("shen-jit.function", 1, function(sym)
  local name = R.is_symbol(sym) and sym.name
  if type(sym) == "function" then return sym end
  return name and P.F[name] or P.F["shen.f-error"](sym)
end)
P.defprim("shen-jit.same?", 2, function(a, b) return a == b end)
P.defprim("shen-jit.fixnum?", 1, function(n)
  return type(n) == "number" and n == math.floor(n) and n >= -2147483648 and n <= 2147483647
end)
P.defprim("shen-jit.filled-vector", 2, function(n, value)
  if type(n) ~= "number" or n < 0 or n ~= math.floor(n) then
    return P.F["absvector"](n)
  end
  local v = P.F["absvector"](n)
  for i = 0, n - 1 do v[i + 2] = value end
  return v
end)
P.defprim("shen-jit.quotient", 2, function(a, b)
  assert(b ~= 0 and a == math.floor(a) and b == math.floor(b))
  local q = math.modf(a / b)
  return q
end)
P.defprim("shen-jit.remainder", 2, function(a, b)
  assert(b ~= 0 and a == math.floor(a) and b == math.floor(b))
  local q = math.modf(a / b)
  return a - q * b
end)
P.defprim("shen-jit.dict-find", 2, function(dict, key)
  local index = P.F["shen.dict-index"](dict, key)
  local bucket = P.F["shen.<-dict-bucket"](dict,index)
  while bucket ~= R.NIL do
    if not R.is_cons(bucket) then return P.F["shen.f-error"](dict) end
    local entry = bucket[1]
    if R.is_cons(entry) and P.F["="](entry[1], key) then return entry end
    bucket = bucket[2]
  end
  return R.NIL
end)
P.defprim("shen-jit.deref=", 3, function(a, b, bindings)
  local deref = P.F["shen.deref"]
  local function eq(x, y)
    x, y = deref(x, bindings), deref(y, bindings)
    if P.F["="](x, y) then return true end
    if R.is_cons(x) and R.is_cons(y) then
      return eq(x[1], y[1]) and eq(x[2], y[2])
    end
    return false
  end
  return eq(a, b)
end)
P.defprim("shen-jit.reserve-pvars", 3, function(bindings, marker, count)
  assert(marker == R.intern("shen.-null-"))
  local first = bindings[3]
  local newpv = P.F["shen.newpv"]
  for _ = 1, count do newpv(bindings) end
  return first
end)
P.defprim("shen-jit.gc-pvars", 3, function(bindings, result, count)
  local gc = P.F["shen.gc"]
  for _ = 1, count do result = gc(bindings, result) end
  return result
end)
local required = {
  "shen-jit.function", "shen-jit.same?", "shen-jit.dict-find",
  "shen-jit.deref=", "shen-jit.reserve-pvars", "shen-jit.gc-pvars",
  "shen-jit.filled-vector", "shen-jit.fixnum?", "shen-jit.quotient",
  "shen-jit.remainder",
}
for _, name in ipairs(required) do P.F["update-lambda-table"](R.intern(name), P.FA[P.F[name]]) end
-- The upstream generator embeds the prior function as a call head. Bind
-- that exact function to a private symbol before emitting ordinary KLambda.
local aliases = {}
local function lower(x)
  if type(x) == "function" then
    if not aliases[x] then
      local sym = P.F.gensym(R.intern("pr28.saved"))
      P.defprim(sym.name, assert(P.FA[x], "unknown callable arity"), x)
      aliases[x] = sym
    end
    return aliases[x]
  end
  if not R.is_cons(x) then return x end
  local a,b = lower(x[1]),lower(x[2])
  if a == x[1] and b == x[2] then return x end
  return R.cons(a,b)
end
local eval = P.eval
P.eval = function(form)
  if R.is_cons(form) and form[1] == R.intern("defun") then
    local name = form[2][1]
    if R.is_symbol(name) then
      local value = eval(lower(form))
      if P.F["arity"](name) < 0 then P.F["update-lambda-table"](name, P.FA[P.F[name.name]]) end
      return value
    end
  end
  return eval(form)
end
local function load(path)
  local ok, err = pcall(S.call, "load", path)
  if not ok then
    io.stderr:write("DEFERRED THORN load failed for ", path, ": ", R.to_str(err), "\n")
    os.exit(4)
  end
end
load(root .. "/tests/thorn-setup.shen")
-- fn_fast returns the direct function. Snapshot the actual lambda property
-- independently so both upstream identity guards remain meaningful.
local file = assert(io.open(root .. "/tools/thorn-memo.shen"))
local code, count = file:read("*a"):gsub("%(fn F%)", "(get F shen.lambda-form (value *property-vector*))")
file:close()
assert(count == 1)
local path = os.tmpname()
local out = assert(io.open(path, "w"))
out:write(code)
out:close()
local loaded, err = pcall(S.call, "load", path)
os.remove(path)
assert(loaded, R.to_str(err))
local enabled, enable_err = pcall(S.eval, "(thorn.memo.enable)")
if not enabled then
  io.stderr:write("DEFERRED PR28 memo enable failed: ",R.to_str(enable_err),"\n")
  os.exit(4)
end
if arg[2]=="cache" then S.eval("(thorn.memo.configure auto auto auto)") end
load(problem)
assert(S.eval("(thorn.memo.eligible? (steamroller))") == true, "ineligible query")
assert((P.GLOBALS["thorn.memo.capacity"] > 0) == (arg[2]=="cache"))
-- Observe activation at the call boundary, including the no-cache run.
local search = P.GLOBALS["thorn.memo.search"]
local active = false
P.GLOBALS["thorn.memo.search"] = function(goal)
  active = P.GLOBALS["thorn.scan.active"]
  return search(goal)
end
local ok, result = pcall(S.eval, "(<-kb (steamroller))")
if not ok then
  io.stderr:write("DEFERRED specialized THORN query failed: ",R.to_str(result),"\n")
  os.exit(5)
end
assert(result == true and active == true)
print("PR28 specialized query result: " .. tostring(result))
assert(P.GLOBALS["thorn.scan.active"] == false)
if arg[2] == "cache" then
  local hits = P.GLOBALS["thorn.memo.hits"]
  print("hits",hits,"saved",P.GLOBALS["thorn.memo.saved"])
  assert(hits > 0 and P.GLOBALS["thorn.memo.cache"] == R.NIL)
end
-- Replacing either binding must disqualify a previously eligible database.
local entry = P.GLOBALS["thorn.scan.entries"][1]
local sym = entry[1]
local original = P.F[sym.name]
local function eligible() return S.eval("(thorn.memo.eligible? (steamroller))") end
P.F[sym.name] = function(...) return original(...) end
assert(eligible() == false)
P.F[sym.name] = original
assert(eligible() == true)
P.F["update-lambda-table"](sym, P.F.arity(sym))
assert(eligible() == false)
