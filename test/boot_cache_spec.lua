-- test/boot_cache_spec.lua — PORT-AUTHORED coverage for the boot caches
-- (pyrex41/shen-lua#46).
--
-- Two layers of the boot are cached, and each replaces work that used to be
-- redone on every single start:
--
--   * the kernel bytecode cache (~/.cache/shen-lua/kernel-<build>.bin) holds the
--     compiled ShenOSKernel 42.2 modules, including the precompiled stdlib
--     (klambda/stlib.kl);
--   * (until 43.2 a sidecar, <kernel cache>.stlib, held the stdlib signatures'
--     dumped prolog abstractions; 43.3 precompiles them into stlib.kl, so that
--     sidecar is gone). The two datatype rule compiles stay in
--     <kernel cache>.stlibdt;
--   * two kernel functions that used to run the compiler at boot,
--     shen.lambda-entry and shen.assoc->, are native.
--
-- The single property that makes all of that legitimate is that a CACHED boot
-- and an UNCACHED one must be indistinguishable at the Shen level. That is what
-- this spec pins, end to end, by booting subprocesses in every cache
-- configuration and diffing a state fingerprint — plus the two natives against
-- the compiled-KL definitions they replace, in process.
--
--   luajit test/boot_cache_spec.lua

local npass, nfail = 0, 0
local function check(cond, name)
  if cond then npass = npass + 1
  else
    nfail = nfail + 1
    io.write("FAIL: ", name, "\n")
  end
end

local here = arg[0]:gsub("test/[^/]*$", "")
if here == "" then here = "./" end
package.path = here .. "?.lua;" .. package.path
local KERNEL = require("kernels").select()
local SIGF = require("kernels").find(KERNEL).sigf
assert(SIGF, "add sigf for kernel " .. KERNEL .. " to kernels.lua")

local function sh_quote(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local function run(cmd)
  local h = io.popen(cmd .. " 2>&1")
  if not h then return "", -1 end
  local out = h:read("*a") or ""
  h:close()
  return out
end

-- ---------------------------------------------------------------------------
-- Seed a real kernel cache with a spine too long for recursive decoding.
-- Only the writer seeds it, so a silent recompile in the reader cannot pass.
if jit then
  local path = os.tmpname()
  local script = [[
local R, C, P = require("runtime"), require("compiler"), require("boot")
if os.getenv("SEED") == "yes" then
  local list = false
  for i = 50000, 1, -1 do list = R.cons(i, list) end
  C.KDATA[1] = R.cons(R.cons("C\n", R.intern("end")), list)
  C.KDATA[2] = R.cons(true, R.NIL)
end
P.load_kernel(false)
local root = C.KDATA[1]
assert(R.is_cons(root) and R.is_cons(root[1]))
assert(root[1][1] == "C\n" and root[1][2] == R.intern("end"))
local rest = root[2]
for i = 1, 50000 do assert(R.is_cons(rest) and rest[1] == i); rest = rest[2] end
assert(rest == false and C.KDATA[2][1] == true and C.KDATA[2][2] == R.NIL)
print("spine ok")
]]
  for _, seed in ipairs({"yes", "no"}) do
    local out = run("env LUA_PATH=" .. sh_quote(here .. "?.lua;;")
      .. " SHEN_FASL=off SHEN_KERNEL_CACHE=" .. sh_quote(path)
      .. " SEED=" .. seed .. " luajit -e " .. sh_quote(script))
    check(out:find("spine ok", 1, true), "long KDATA spine, seed=" .. seed .. ": " .. out)
  end
  os.remove(path)
end

-- Part 1 — a cached boot is indistinguishable from an uncached one.
--
-- The fingerprint covers exactly the state the caches reconstruct rather than
-- recompute: shen.*sigf* (the 161 signatures, by name AND order — assoc-> order
-- is observable), the lambda table size, the datatype tables, and the two
-- counters (`declare` and shen.lambda-function used to consume gensyms that a
-- cached boot never spends, so they are recorded and restored). It also runs a
-- real typecheck, so a signature closure that replayed to something merely
-- shaped right still fails here.
-- ---------------------------------------------------------------------------
local FINGERPRINT = [[
package.path = %s .. "?.lua;" .. package.path
local R = require("runtime")
local P = require("boot")
P.load_kernel(false); P.initialise()
local function names(l)
  local out = {}
  while R.is_cons(l) do
    local e = l[1]
    out[#out+1] = R.is_cons(e) and (R.is_symbol(e[1]) and e[1].name or "?")
                  or (R.is_symbol(e) and e.name or "?")
    l = l[2]
  end
  return out
end
local sig = names(P.GLOBALS["shen.*sigf*"])
print("sigf " .. #sig .. " " .. table.concat(sig, ","))
print("userdefs " .. #names(P.GLOBALS["shen.*userdefs*"]))
print("arity " .. tostring(P.F["arity"](R.intern("filter"))))
print("alldatatypes " .. table.concat(names(P.GLOBALS["shen.*alldatatypes*"]), ","))
print("datatypes " .. table.concat(names(P.GLOBALS["shen.*datatypes*"]), ","))
print("gensym " .. tostring(P.GLOBALS["shen.*gensym*"]))
print("infs " .. tostring(P.GLOBALS["shen.*infs*"]))
P.GLOBALS["*hush*"] = true
local forms = P.F["read-from-string"](
  [==[(tc +) (define bcs-sq {number --> number} X -> (* X X)) (bcs-sq 7)]==])
local last
while R.is_cons(forms) do last = P.F["eval"](forms[1]); forms = forms[2] end
print("typecheck " .. tostring(last))
]]

do
  local script = os.tmpname() .. ".lua"
  local h = io.open(script, "w")
  h:write(FINGERPRINT:format(string.format("%q", here)))
  h:close()

  -- Every configuration gets a private fasl dir, so "cold" really is cold and
  -- the developer's ~/.cache state cannot make this pass or fail.
  local function fresh() local d = os.tmpname(); os.remove(d); return d end
  local kcache = os.tmpname(); os.remove(kcache)
  local function boot(env)
    return run("env " .. env .. " luajit " .. sh_quote(script))
  end

  local d1, d2 = fresh(), fresh()
  -- (a) nothing cached at all: the reference
  local ref = boot("SHEN_KERNEL_CACHE=off SHEN_FASL=off")
  -- (b) kernel bytecode cache + stdlib datatype cache cold, then warm
  local kc = "SHEN_KERNEL_CACHE=" .. sh_quote(kcache)
  local kcold = boot(kc .. " SHEN_FASL_DIR=" .. sh_quote(d1))
  local sidecar = io.open(kcache .. ".stlib", "rb")
  local sidecar_data = sidecar and sidecar:read("*a")
  if sidecar then sidecar:close() end
  local dtf = io.open(kcache .. ".stlibdt", "rb")
  local dt_data = dtf and dtf:read("*a")
  if dtf then dtf:close() end
  local kwarm = boot(kc .. " SHEN_FASL_DIR=" .. sh_quote(d1))
  local kwarm2 = boot(kc .. " SHEN_FASL_DIR=" .. sh_quote(d2))

  -- The kernel, its extensions, checked-integer, and the precompiled stdlib
  -- signatures.
  check(ref:find("sigf " .. SIGF .. " ", 1, true) ~= nil,
        "#46: uncached boot registers kernel, extension, checked-integer and stdlib signatures")
  check(ref:find("typecheck 49", 1, true) ~= nil,
        "#46: uncached boot typechecks a user definition")
  check(ref:find("arity 2", 1, true) ~= nil,
        "#46: stdlib functions are registered (arity filter = 2)")
  check(kcold == ref, "#46: cold kernel-bytecode-cache boot == uncached boot")
  check(sidecar_data == nil,
        "#46: no stdlib signature sidecar since 43.3 (signatures are precompiled in stlib.kl)")
  check(dt_data ~= nil and dt_data:sub(1, 7) == "SHENDT1",
        "#46: a cold boot writes the stdlib datatype cache")
  check(kwarm == ref, "#46: WARM kernel-bytecode-cache + datatype cache boot == uncached boot")
  check(kwarm2 == ref, "#46: warm boot with a fresh fasl dir == uncached boot")

  -- A damaged datatype cache must be a miss (the real rule compile runs), never
  -- an error or a half-applied replay.
  do
    local w = io.open(kcache .. ".stlibdt", "wb")
    w:write((dt_data or "SHENDT1\n"):sub(1, 400)); w:close()
    local damaged = boot(kc .. " SHEN_FASL_DIR=" .. sh_quote(d1))
    check(damaged == ref, "#46: a truncated datatype cache falls back to the real compile")
    local again = boot(kc .. " SHEN_FASL_DIR=" .. sh_quote(d1))
    check(again == ref, "#46: the datatype cache is rewritten after a miss")
  end

  os.remove(script); os.remove(kcache); os.remove(kcache .. ".stlib"); os.remove(kcache .. ".stlibdt")
  for _, d in ipairs({ d1, d2 }) do os.execute("rm -rf " .. sh_quote(d)) end
end

-- ---------------------------------------------------------------------------
-- Part 1b — the default kernel cache is per-user, not per-cwd (issue #87).
--
-- With SHEN_KERNEL_CACHE unset the cache (and, when fasl is on, its .stlibdt
-- sidecar) goes to
-- $XDG_CACHE_HOME/shen-lua/, else $HOME/.cache/shen-lua/, created on first
-- write; nothing is written into the directory shen runs from.
-- ---------------------------------------------------------------------------
do
  local function fresh() local d = os.tmpname(); os.remove(d); return d end
  local function ls(d)
    local out = {}
    local h = io.popen("ls -A " .. sh_quote(d) .. " 2>/dev/null")
    for l in h:lines() do out[#out + 1] = l end
    h:close()
    table.sort(out)
    return table.concat(out, " ")
  end
  -- boot_in changes directory, so the launcher path must be absolute
  local abs = here:sub(1, 1) == "/" and here or ((os.getenv("PWD") or ".") .. "/" .. here)
  local shen_bin = sh_quote(abs .. "bin/shen")
  local function boot_in(cwd, env)
    os.execute("mkdir -p " .. sh_quote(cwd))
    return run("cd " .. sh_quote(cwd) .. " && env -u SHEN_KERNEL_CACHE -u XDG_CACHE_HOME "
               .. env .. " SHEN_FASL=off luajit " .. shen_bin .. " -e '(+ 1 2)'")
  end

  -- A warm kernel cache built with a codegen switch one way is not reused the
  -- other way: the boot rebuilds it, so the file changes.
  do
    local root = fresh()
    local xdg, home = root .. "/xdg", root .. "/home"
    local base = "XDG_CACHE_HOME=" .. sh_quote(xdg) .. " HOME=" .. sh_quote(home)
    local function cache_data()
      local name = ls(xdg .. "/shen-lua"):match("kernel%-%x+%.bin")
      local h = name and io.open(xdg .. "/shen-lua/" .. name, "rb")
      if not h then return nil end
      local d = h:read("*a"); h:close(); return d
    end
    local out = boot_in(root .. "/cwd", base)
    check(out:match("3%s*$") ~= nil, "codegen switches: default boot works")
    local before = cache_data()
    boot_in(root .. "/cwd", base)
    check(before ~= nil and cache_data() == before, "codegen switches: a repeated boot hits the cache")
    for _, sw in ipairs({ "SHEN_TRMC", "SHEN_UNCURRY", "SHEN_HOIST_LAMBDA", "SHEN_SINK_COUNT", "SHEN_FREEZE_CONT" }) do
      before = cache_data()
      out = boot_in(root .. "/cwd", base .. " " .. sw .. "=off")
      check(out:match("3%s*$") ~= nil, "codegen switches: boot with " .. sw .. "=off works (got " .. out .. ")")
      check(cache_data() ~= before, sw .. "=off does not reuse the default kernel cache")
      boot_in(root .. "/cwd", base)
    end
  end

  local root = fresh()
  local cwd, xdg, home = root .. "/cwd", root .. "/xdg", root .. "/home"
  local out = boot_in(cwd, "XDG_CACHE_HOME=" .. sh_quote(xdg) .. " HOME=" .. sh_quote(home))
  check(out:match("3%s*$") ~= nil, "#87: boot with the default cache path works (got " .. out .. ")")
  check(ls(cwd) == "", "#87: nothing is written into the cwd (got " .. ls(cwd) .. ")")
  local files = ls(xdg .. "/shen-lua")
  check(files:match("^kernel%-%x+%.bin$") ~= nil,
        "#87: kernel cache lands in $XDG_CACHE_HOME/shen-lua (got " .. files .. ")")
  check(ls(home) == "", "#87: $HOME is untouched when XDG_CACHE_HOME is set")
  out = boot_in(cwd, "XDG_CACHE_HOME=" .. sh_quote(xdg) .. " HOME=" .. sh_quote(home))
  check(out:match("3%s*$") ~= nil, "#87: warm boot from the per-user cache works")

  out = boot_in(cwd, "HOME=" .. sh_quote(home))
  files = ls(home .. "/.cache/shen-lua")
  check(out:match("3%s*$") ~= nil and files:match("^kernel%-%x+%.bin$") ~= nil,
        "#87: without XDG_CACHE_HOME the cache lands in $HOME/.cache/shen-lua (got " .. files .. ")")
  check(ls(cwd) == "", "#87: still nothing in the cwd")

  -- an unwritable cache location is not an error: the kernel just is not cached
  local ro = root .. "/ro"
  os.execute("mkdir -p " .. sh_quote(ro) .. " && chmod 555 " .. sh_quote(ro))
  out = boot_in(cwd, "XDG_CACHE_HOME=" .. sh_quote(ro .. "/sub") .. " HOME=" .. sh_quote(home))
  check(out:match("3%s*$") ~= nil, "#87: an unwritable cache dir still boots (got " .. out .. ")")
  os.execute("chmod 755 " .. sh_quote(ro))
  os.execute("rm -rf " .. sh_quote(root))
end

-- ---------------------------------------------------------------------------
-- Part 2 — the two natives against the compiled-KL definitions they replace.
--
-- shen.assoc-> (reader.kl) and shen.lambda-entry (declarations.kl) are now Lua.
-- Both are load-bearing for shen.*lambdatable* / shen.*sigf* / shen.*datatypes*,
-- so compile the kernel's own definitions under an alias and compare.
-- ---------------------------------------------------------------------------
package.path = here .. "?.lua;" .. package.path
local R = require("runtime")
local C = require("compiler")
local P = require("boot")
P.load_kernel(false)
P.initialise()
local F = P.F

do
  -- shen.assoc->: compile the kernel definition under an alias name.
  local src = assert(io.open(here .. "klambda/" .. KERNEL .. "/reader.kl", "rb")):read("*a")
  for _, f in ipairs(R.read_all(src)) do
    if R.is_cons(f) and R.is_symbol(f[1]) and f[1].name == "defun"
       and R.is_cons(f[2]) and R.is_symbol(f[2][1])
       and f[2][1].name == "shen.assoc->" then
      P.load_chunk(C.compile_top(f):gsub("shen%.assoc%->", "spec.assoc->"), "alias")()
    end
  end
  local kl = F["spec.assoc->"]
  check(kl ~= nil, "#46: kernel shen.assoc-> compiled under an alias")

  local S = R.intern
  local function list(...)
    local t, a = R.NIL, {...}
    for i = #a, 1, -1 do t = R.cons(a[i], t) end
    return t
  end
  local pair = R.cons
  local cases = {
    { S"a", 1, R.NIL },                                     -- empty list
    { S"a", 1, list(pair(S"a", 9)) },                        -- replace only
    { S"b", 2, list(pair(S"a", 9)) },                        -- append at end
    { S"c", 3, list(pair(S"a",9), pair(S"b",8), pair(S"c",7), pair(S"d",6)) },
    { S"a", 3, list(pair(S"a",9), pair(S"b",8), pair(S"a",7)) },  -- first wins
    { S"z", 3, list(pair(S"a",9), pair(S"b",8)) },
    { S"z", 3, list(S"not-a-pair", pair(S"b",8)) },          -- non-pair entry
    { 5,    3, list(pair(5,9), pair(6,8)) },                 -- numeric keys
    { "s",  3, list(pair("s",9)) },                          -- string keys
    { S"a", 1, R.cons(pair(S"b",1), S"improper") },          -- improper tail
    { S"a", 1, S"improper" },                                -- not a list
  }
  local bad = 0
  for i, c in ipairs(cases) do
    local ok1, r1 = pcall(kl, c[1], c[2], c[3])
    local ok2, r2 = pcall(F["shen.assoc->"], c[1], c[2], c[3])
    -- errors: both must fail (the message names the alias in one case, so the
    -- comparison is on success/failure plus the value)
    if ok1 ~= ok2 then bad = bad + 1
    elseif ok1 and R.to_str(r1) ~= R.to_str(r2) then bad = bad + 1 end
    if bad > 0 and i == #cases then break end
  end
  check(bad == 0, "#46: native shen.assoc-> matches the compiled-KL definition")
end

do
  -- shen.lambda-entry: rebuild the KL result (eval-kl of shen.lambda-function)
  -- and compare full application, partial application, and the arity 0 / -1
  -- cases, over a spread of live arities.
  local function kl_entry(name)
    local ar = F["arity"](name)
    if ar == -1 or ar == 0 then return R.NIL end
    return R.cons(name, F["eval-kl"](
      F["shen.lambda-function"](R.cons(name, R.NIL), ar)))
  end
  local probes = {
    { "hd",           { R.cons(1, R.cons(2, R.NIL)) } },
    { "cons",         { 1, R.NIL } },
    { "append",       { R.cons(1, R.NIL), R.cons(2, R.NIL) } },
    { "shen.assoc->", { R.intern("k"), 1, R.NIL } },
    { "reverse",      { R.cons(1, R.cons(2, R.NIL)) } },
    { "nth",          { 1, R.cons(7, R.NIL) } },
    { "map",          { R.intern("hd"), R.cons(R.cons(1, R.NIL), R.NIL) } },
    { "+",            { 2, 3 } },
  }
  local bad, npartial, nprobed = 0, 0, 0
  for _, p in ipairs(probes) do
    local sym = R.intern(p[1])
    local a, b = kl_entry(sym), F["shen.lambda-entry"](sym)
    if not (R.is_cons(a) and R.is_cons(b)) then
      -- both must agree that this name has no lambda table entry
      if R.is_cons(a) ~= R.is_cons(b) then bad = bad + 1 end
      goto continue
    end
    nprobed = nprobed + 1
    local function apply_all(fn)
      local cur = fn
      for _, x in ipairs(p[2]) do cur = P.APP(cur, x) end
      return cur
    end
    local ok1, r1 = pcall(apply_all, a[2])
    local ok2, r2 = pcall(apply_all, b[2])
    if ok1 ~= ok2 or (ok1 and R.to_str(r1) ~= R.to_str(r2)) then bad = bad + 1 end
    if #p[2] > 1 then
      -- a partial application must still be a function on both sides
      npartial = npartial + 1
      if type(P.APP(a[2], p[2][1])) ~= type(P.APP(b[2], p[2][1])) then bad = bad + 1 end
    end
    ::continue::
  end
  check(bad == 0, "#46: native shen.lambda-entry matches the compiled-KL definition")
  check(nprobed >= 6, "#46: lambda-entry differential covered the probe set (" .. nprobed .. ")")
  check(npartial > 0, "#46: lambda-entry partial application was exercised")
  check(F["shen.lambda-entry"](R.intern("stinput")) == R.NIL,
        "#46: lambda-entry is () for an arity-0 name")
  check(F["shen.lambda-entry"](R.intern("no-such-function-xyz")) == R.NIL,
        "#46: lambda-entry is () for an unknown name")
end

io.write(("boot_cache_spec: %d pass, %d fail\n"):format(npass, nfail))
os.exit(nfail == 0 and 0 or 1)
