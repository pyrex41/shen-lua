-- prolog_compile.lua — retargets the kernel's Prolog clause compiler onto the
-- soa32 substrate (prolog_engine.lua).
--
-- STRATEGY: we do NOT re-implement shen.compile-head/compile-body. The legacy
-- `shen.compile-prolog` (klambda/prolog.kl:27) runs unchanged and produces a
-- KL `(define Name P1..Pk B L K C -> Body)` form whose Body is built from a
-- small CLOSED vocabulary (let/if/=/cons?/hd/tl/freeze/thaw/do + the engine
-- prims lazyderef/deref/pvar?/bind!/newpv/gc/unlocked?/cut/unlock/incinfs +
-- goal calls + the builtins when/is/is!/bind/var?/return/fork/findall/call).
-- We TRANSLATE that form into direct-coded Lua against the substrate ABI:
--
--   NativePred[name] = function(a1..ak, n, cont) -> result-or-false
--
-- so clause order, +m/-m modes, stpart var allocation, and the cut-counter
-- structure are inherited from the battle-tested kernel compiler instead of
-- re-derived. Continuations are DEFUNCTIONALIZED: every (freeze E) in a
-- goal-continuation position becomes a statically-lifted chunk-local Lua
-- function + an integer handle (E.newcontN) capturing free vars in the int32
-- capture buffer; let-bound freezes / GoTo lambda chains that are only
-- invoked locally are CLOSURE-CONVERTED to static functions called with their
-- free vars as extra arguments — zero allocation.
--
-- DUAL REGISTRATION: the F["shen.compile-prolog"] wrapper returns the legacy
-- define form unchanged (so the legacy curried-CPS predicate is registered
-- exactly as before) and ADDITIONALLY translates it natively. Native code is
-- only entered through native query paths (the prolog? routing below, and
-- the Phase-3 typecheck driver); anything the translator cannot handle just
-- leaves NativePred[name] unset and the legacy path serves it.
--
-- prolog? ROUTING: F["shen.call-prolog"] (the macro helper) is wrapped: when
-- every predicate named in the query body is native-compiled (and the body
-- avoids call/findall, which can dispatch closures we cannot), the query is
-- compiled AT MACRO TIME into a synthetic native predicate and the expansion
-- becomes a direct call to the native runner. Otherwise the original
-- expansion (legacy CPS) is returned. SHEN_PROLOG_NATIVE=off disables the
-- routing (translation still happens; it is inert).

local R = require("runtime")
local C = require("compiler")

-- 5.2+ compatibility shims (this module only runs under LuaJIT today — it is
-- loaded via prolog_engine.lua, which is FFI-gated — but keep it loadable).
local unpack = table.unpack or unpack
local loadstring = loadstring or load

-- A value in return position: `THAWN(x)` (a counted, non-tail thaw) as the
-- whole expression becomes `THAW(x)`, a proper tail call that neither grows
-- the stack nor counts toward a segment (prolog_engine.lua, #85).
local function tail_return(val)
  if val:sub(1, 6) ~= "THAWN(" then return val end
  local depth, i, n = 0, 6, #val
  while i <= n do
    local c = val:sub(i, i)
    if c == '"' then
      i = i + 1
      while i <= n and val:sub(i, i) ~= '"' do
        if val:sub(i, i) == "\\" then i = i + 1 end
        i = i + 1
      end
    elseif c == "(" then depth = depth + 1
    elseif c == ")" then
      depth = depth - 1
      if depth == 0 then
        if i == n then return "THAW(" .. val:sub(7) end
        return val
      end
    end
    i = i + 1
  end
  return val
end

local M = {}

local E, P, F            -- bound in install()
local NP                 -- E.NativePred

-- ---------------------------------------------------------------------------
-- KL list helpers
-- ---------------------------------------------------------------------------
local Cons, Symbol, NIL = R.Cons, R.Symbol, R.NIL
local getmt = getmetatable

local function is_cons(x) return getmt(x) == Cons end
local function is_sym(x) return getmt(x) == Symbol end
local function sname(x) return x.name end

local function lst2tbl(l)
  local t, n = {}, 0
  while is_cons(l) do n = n + 1; t[n] = l[1]; l = l[2] end
  return t, n
end

local function is_klvar(x)
  return is_sym(x) and x.name:match("^%u") ~= nil
end

local SYM = setmetatable({}, { __index = function(t, k)
  local s = R.intern(k); rawset(t, k, s); return s
end })

-- ---------------------------------------------------------------------------
-- free-variable computation (first-occurrence order)
-- ---------------------------------------------------------------------------
local function fv_walk(e, bound, out, seen)
  if is_klvar(e) then
    local n = e.name
    if not bound[n] and not seen[n] then
      seen[n] = true; out[#out + 1] = n
    end
  elseif is_cons(e) then
    local h = e[1]
    if h == SYM["let"] and is_cons(e[2]) and is_cons(e[2][2]) then
      -- single- or multi-binding let: (let V1 E1 [V2 E2 ...] Body)
      local v, ex = e[2][1], e[2][2][1]
      local rest = e[2][2][2]
      local body
      if rest[2] == NIL then
        body = rest[1]
      else
        body = R.cons(SYM["let"], rest)
      end
      fv_walk(ex, bound, out, seen)
      local saved = bound[v.name]
      bound[v.name] = true
      fv_walk(body, bound, out, seen)
      bound[v.name] = saved
    elseif h == SYM["lambda"] and is_cons(e[2]) and is_cons(e[2][2]) then
      local v, body = e[2][1], e[2][2][1]
      local saved = bound[v.name]
      bound[v.name] = true
      fv_walk(body, bound, out, seen)
      bound[v.name] = saved
    else
      while is_cons(e) do
        fv_walk(e[1], bound, out, seen)
        e = e[2]
      end
    end
  end
end

local function freevars(e)
  local out = {}
  fv_walk(e, {}, out, {})
  return out
end

-- ---------------------------------------------------------------------------
-- the translator
-- ---------------------------------------------------------------------------
-- ctx = {
--   buf      : chunk-level lines (lifted static fns / conts)
--   nlift    : lifted-fn counter
--   nlocal   : local counter
--   fail     : error escape (translation refused)
-- }
-- env maps KL var name -> { lua = <local name>, kind = "term"|"count"|"cont"
--                           |"result", or kind = "static" with .fn/.params/.fvs }
--
-- Emission is ANF-ish: compile_* appends statements to `out` and returns a
-- Lua expression string for the value.

local BUILTIN_GOALS = {
  ["when"] = true, ["is"] = true, ["is!"] = true, ["bind"] = true,
  ["var?"] = true, ["return"] = true, ["fork"] = true, ["findall"] = true,
  ["call"] = true,
}

-- A call to another predicate by name. Records the callee (the driver
-- closure in typecheck_native.lua follows these) and resolves through MISS so
-- a name with no native predicate raises E.native_miss rather than calling
-- nil.
local function np_ref(ctx, nm)
  ctx.callees[nm] = true
  local q = string.format("%q", nm)
  return "(NP[" .. q .. "] or MISS(" .. q .. "))"
end

local function refuse(ctx, why)
  ctx.failed = why
  error(ctx.fail, 0)
end

-- ctx.fnloc counts the locals (params included) declared so far in the Lua
-- function being emitted, across all branches: an upper bound on what Lua
-- checks against its 200-locals-per-function cap.
local function newlocal(ctx, pfx)
  ctx.nlocal = ctx.nlocal + 1
  ctx.fnloc = ctx.fnloc + 1
  return (pfx or "v") .. ctx.nlocal
end

-- On the split retry (see translate_core), past this many locals a let chain
-- continues in a lifted static. The margin covers locals a single let can
-- add after the check (if-chains, fork, guard imports).
local LET_SPLIT_LOCALS = 120

-- The wide retry (see translate_core) is for predicates that still pass a
-- Lua limit after splitting: a 40+ premise consume helper hands ~2N
-- captures to one constructor call (250 registers), its lifted functions
-- outgrow the chunk's locals, and one function can reference more than 60
-- of them as upvalues. In wide mode:
--   * a static with more than WIDE_CAPS parameters takes its free vars as
--     one table T (read as T[i]), and splitting never refuses;
--   * a continuation with more than WIDE_CAPS captures reads CAPREF(base, i)
--     at each use instead of copying every capture into a local;
--   * a handle with more than WIDE_NEWCONT captures is built by
--     NEWCONTT(fn, {...}): same capbuf layout, no wide argument list;
--   * lifted functions are fields of one chunk table LT;
--   * a cons chain longer than WIDE_CONS is built by CONSL({...}, tail).
local WIDE_SPLIT_LOCALS = 60
local WIDE_CAPS = 24
local WIDE_NEWCONT = 48
local WIDE_CONS = 16

local function indent(d) return string.rep("  ", d) end

-- A let extends env with a child table that __index-chains to its parent.
-- LuaJIT gives up on __index chains of 100 tables ("loop in gettable"), and
-- a wide sequent rule's consume helper nests that many lets. Every
-- ENV_FLATTEN levels the chain is collapsed into one table (inner bindings
-- win) whose __index is the chain's root lookup (nil, or a lift_static /
-- lift_cont penv function), so lookups see exactly the same bindings.
-- Parents are never written after a child is created, so the copy is safe.
local ENV_FLATTEN = 32

local function extend_env(env)
  local mt = getmetatable(env)
  local depth = (mt and mt.depth or 0) + 1
  if depth < ENV_FLATTEN then
    return setmetatable({}, { __index = env, depth = depth })
  end
  local flat, t, root = {}, env, nil
  while t do
    for k, v in pairs(t) do
      if flat[k] == nil then flat[k] = v end
    end
    local tmt = getmetatable(t)
    local idx = tmt and tmt.__index
    if type(idx) == "table" then
      t = idx
    else
      root = idx; t = nil
    end
  end
  return setmetatable({}, { __index = setmetatable(flat, { __index = root, depth = 1 }), depth = 2 })
end

local compile_value  -- fwd: control/result position
local compile_term   -- fwd: term-construction position
local static_fvs     -- fwd: free vars of a static about to be lifted

-- atom constant: interned at translate time, inlined as a number literal
local function atomconst(x)
  return tostring(E.atom(x))
end

-- lift an embedded Shen expression (a when-test / is-RHS / computed goal arg)
-- into a KL defun called with materialized term arguments. Returns the Lua
-- call expression.
local guard_n = 0

-- A guard argument that names one engine term: (shen.deref X B) or a bare
-- term variable X (the driver may already have dereferenced X, as the 43.1
-- deref-hoisted by-hypothesis-h does). Returns its Lua local, else nil.
local function guard_term_ref(x, env)
  if is_cons(x) and x[1] == SYM["shen.deref"] and is_cons(x[2]) then
    x = x[2][1]
  end
  if is_klvar(x) then
    local b = env[x.name]
    if b and b.kind == "term" then return b.lua end
  end
  return nil
end

local function lift_guard(ctx, e, env, out, d)
  -- (= T1 T2) over two engine terms: compare in the arena (E.eqterm) instead
  -- of materializing both sides to Shen lists and calling `=`. This is the
  -- by-hypothesis check, run once per hypothesis per goal; materializing it
  -- was ~75% of a typecheck-heavy run.
  if is_cons(e) and e[1] == SYM["="] and is_cons(e[2]) and is_cons(e[2][2])
     and e[2][2][2] == NIL then
    local a = guard_term_ref(e[2][1], env)
    local b = a and guard_term_ref(e[2][2][1], env)
    if b then return "EQTERM(" .. a .. ", " .. b .. ")" end
  end
  -- replace (shen.deref X B) / (shen.lazyderef X B) with fresh params
  local params, args = {}, {}
  local seen = {}   -- engine var -> param (dedupe repeated references)
  local function mkparam(luaname)
    if seen[luaname] then return seen[luaname] end
    local i = #params + 1
    params[i] = R.intern("GP" .. i)
    args[i] = luaname
    seen[luaname] = params[i]
    return params[i]
  end
  local function strip(x)
    if is_cons(x) then
      local h = x[1]
      if (h == SYM["shen.deref"] or h == SYM["shen.lazyderef"])
         and is_cons(x[2]) and is_klvar(x[2][1]) then
        local vn = x[2][1].name
        local b = env[vn]
        if not b or b.kind ~= "term" then refuse(ctx, "guard derefs non-term " .. vn) end
        return mkparam(b.lua)
      end
      return R.cons(strip(x[1]), strip(x[2]))
    end
    if is_klvar(x) then
      -- bare engine-value variables (the t-star drivers pass raw terms to
      -- helpers like subst) are materialized like deref'd ones; full deref
      -- and materialize agree on everything a Shen helper can observe
      local b = env[x.name]
      if b then
        if b.kind ~= "term" then refuse(ctx, "non-term var in guard: " .. x.name) end
        return mkparam(b.lua)
      end
    end
    return x
  end
  local stripped = strip(e)
  guard_n = guard_n + 1
  local gname = "shen.lua-guard-" .. guard_n
  -- (defun gname (GP1..GPk) stripped)
  local plist = NIL
  for i = #params, 1, -1 do plist = R.cons(params[i], plist) end
  P.eval(R.cons(SYM["defun"], R.cons(R.intern(gname),
           R.cons(plist, R.cons(stripped, NIL)))))
  local call = 'F[' .. string.format("%q", gname) .. ']('
  for i = 1, #args do
    call = call .. (i > 1 and ", " or "") .. "MAT(" .. args[i] .. ")"
  end
  return call .. ")"
end

-- A GOAL in term position — the argument of call/1, of findall/3, or any
-- predicate argument that is later handed to one of them.
--
-- The kernel spells a goal as a PARTIAL APPLICATION: prolog.shen's
-- shen.function-calls leaves an argument of the form (F A1..Ak) as a Shen
-- application, so evaluating it yields a closure still wanting the four
-- Bindings/Lock/Key/Continuation arguments, and (define call Call B L K C ->
-- (Call B L K C)) simply supplies them. The native engine instead spells a
-- goal as a STRUCTURE and dispatches on its head (E.g_call).
--
-- Guard-lifting (F A1..Ak) therefore produced a legacy CPS closure interned
-- as an opaque atom, and E.g_call rejected it with "goal is not a structure".
-- Build the structure the native engine expects instead.
--
-- Returns the Lua expression, or nil when `e` is not a goal (any other
-- embedded Shen computation still guard-lifts).
local function compile_goal_term(ctx, e, env, out, d)
  local h = e[1]
  if not is_sym(h) then return nil end
  local r = M.registry[sname(h)]
  if not r then return nil end
  -- A prolog predicate's Shen arity is (term arity + 4). Only an application
  -- that supplies exactly the term arguments — leaving B L K C outstanding —
  -- denotes a goal; anything else is not what call/1 can complete.
  local parts = lst2tbl(r.form)
  local arrow
  for i = 3, #parts do
    if parts[i] == SYM["->"] then arrow = i; break end
  end
  if not arrow then return nil end
  local nterms = (arrow - 3) - 4
  local a, an = lst2tbl(e[2])
  if an ~= nterms then return nil end
  local acc = "0"   -- NIL
  for i = an, 1, -1 do
    acc = "CONS(" .. compile_term(ctx, a[i], env, out, d) .. ", " .. acc .. ")"
  end
  return "CONS(" .. atomconst(h) .. ", " .. acc .. ")"
end

-- compile a term-construction expression
compile_term = function(ctx, e, env, out, d)
  if is_cons(e) then
    local h = e[1]
    if h == SYM["cons"] and is_cons(e[2]) and is_cons(e[2][2]) then
      if ctx.wide then
        -- every pending CONS argument holds a register
        local elems, t = {}, e
        while is_cons(t) and t[1] == SYM["cons"] and is_cons(t[2]) and is_cons(t[2][2]) do
          elems[#elems + 1] = t[2][1]
          t = t[2][2][1]
        end
        if #elems > WIDE_CONS then
          local parts = {}
          for i, x in ipairs(elems) do parts[i] = compile_term(ctx, x, env, out, d) end
          return "CONSL({" .. table.concat(parts, ", ") .. "}, "
                 .. compile_term(ctx, t, env, out, d) .. ")"
        end
      end
      local a = compile_term(ctx, e[2][1], env, out, d)
      local b = compile_term(ctx, e[2][2][1], env, out, d)
      return "CONS(" .. a .. ", " .. b .. ")"
    elseif h == SYM["shen.lazyderef"] and is_cons(e[2]) then
      local a = compile_term(ctx, e[2][1], env, out, d)
      return "LZD(" .. a .. ")"
    elseif (h == SYM["hd"] or h == SYM["tl"]) and is_cons(e[2]) then
      local a = compile_term(ctx, e[2][1], env, out, d)
      return (h == SYM["hd"] and "CAR(" or "CDR(") .. a .. ")"
    elseif h == SYM["shen.newpv"] then
      return "NEWVAR()"
    elseif h == SYM["shen.deref"] and is_cons(e[2]) then
      -- a full deref in term position: identity in the native engine
      return compile_term(ctx, e[2][1], env, out, d)
    else
      -- a goal (a partially applied prolog predicate) -> native goal structure
      local g = compile_goal_term(ctx, e, env, out, d)
      if g then return g end
      -- embedded Shen computation producing a value -> guard-lift + import
      local call = lift_guard(ctx, e, env, out, d)
      local r = newlocal(ctx)
      out[#out + 1] = indent(d) .. "local " .. r .. " = IMP(" .. call .. ")"
      return r
    end
  elseif is_klvar(e) then
    local b = env[e.name]
    if not b then refuse(ctx, "unbound var in term: " .. e.name) end
    if b.kind ~= "term" then refuse(ctx, "non-term var in term position: " .. e.name) end
    return b.lua
  else
    -- literal atom: symbol / number / string / boolean / ()
    return atomconst(e)
  end
end

-- compile a continuation argument: C-var (handle), let-bound freeze (already
-- a static), or an inline (freeze E) -> lifted cont + newcontN
local function compile_cont(ctx, e, env, out, d)
  if is_klvar(e) then
    local b = env[e.name]
    if not b then refuse(ctx, "unbound cont var " .. e.name) end
    if b.kind == "cont" or b.kind == "result" then return b.lua end
    if b.kind == "static" then
      -- a let-bound freeze passed onward as a continuation: wrap as handle
      if #b.params > 0 then refuse(ctx, "parameterized GoTo used as cont") end
      return ctx:mkhandle(b, out, d)
    end
    refuse(ctx, "bad cont var kind: " .. e.name)
  elseif is_cons(e) and e[1] == SYM["freeze"] and is_cons(e[2]) then
    local body = e[2][1]
    return ctx:lift_cont(body, env, out, d)
  else
    refuse(ctx, "unsupported cont expression")
  end
end

-- compile in control/value position
compile_value = function(ctx, e, env, out, d)
  if e == true then return "true" end
  if e == false then return "false" end
  if is_klvar(e) then
    local b = env[e.name]
    if not b then refuse(ctx, "unbound var: " .. e.name) end
    if b.kind == "static" then refuse(ctx, "static escapes as value") end
    return b.lua
  end
  if not is_cons(e) then
    if e == NIL then return atomconst(e) end
    if type(e) == "number" then return tostring(e) end   -- counter arithmetic
    refuse(ctx, "literal in value position: " .. tostring(e))
  end

  local h = e[1]
  local args = e[2]

  -- (let V Expr Body) — including the kernel's multi-binding form
  -- (let V1 E1 V2 E2 ... Body), which the Shen macro pipeline would desugar
  if h == SYM["let"] and is_cons(args) and is_cons(args[2]) then
    if ctx.split and ctx.fnloc >= (ctx.wide and WIDE_SPLIT_LOCALS or LET_SPLIT_LOCALS) then
      -- a static this wide would split again on its first let (a wide
      -- static takes them as one table)
      local fvs, implicit = static_fvs({}, e, env)
      if ctx.wide or #fvs < LET_SPLIT_LOCALS then
        local st = ctx:lift_static(nil, {}, e, env, fvs, implicit)
        return ctx:callstatic(st, {}, env, out, d)
      end
    end
    local v, ex = args[1], args[2][1]
    local rest = args[2][2]
    local body
    if rest[2] == NIL then
      body = rest[1]
    else
      -- more bindings follow: re-wrap as a nested let
      body = R.cons(SYM["let"], rest)
    end
    local nenv = extend_env(env)
    if is_cons(ex) and (ex[1] == SYM["freeze"] or ex[1] == SYM["lambda"]) then
      -- closure-convert: a let-bound freeze/lambda-chain becomes a static
      -- chunk-level function with its free vars as trailing parameters
      local params, inner = {}, ex
      while is_cons(inner) and inner[1] == SYM["lambda"] do
        params[#params + 1] = inner[2][1]
        inner = inner[2][2][1]
      end
      if is_cons(inner) and inner[1] == SYM["freeze"] then
        -- (freeze E) possibly under lambdas (shen.goto emits one or the other)
        inner = inner[2][1]
      end
      local st = ctx:lift_static(v.name, params, inner, env)
      nenv[v.name] = st
    else
      -- term-producing initializers compile in term mode; everything else
      -- (goal calls, if-chains) is a result
      local kind, ex_lua = "result", nil
      if is_cons(ex) then
        local eh = ex[1]
        if eh == SYM["shen.lazyderef"] or eh == SYM["hd"] or eh == SYM["tl"]
           or eh == SYM["shen.newpv"] or eh == SYM["cons"]
           or eh == SYM["shen.deref"] then
          kind = "term"
          ex_lua = compile_term(ctx, ex, nenv, out, d)
        end
      elseif is_klvar(ex) then
        local b = env[ex.name]
        kind = b and b.kind or "result"
      end
      if not ex_lua then
        ex_lua = compile_value(ctx, ex, nenv, out, d)
      end
      local lv = newlocal(ctx)
      out[#out + 1] = indent(d) .. "local " .. lv .. " = " .. ex_lua
      nenv[v.name] = { lua = lv, kind = kind }
    end
    return compile_value(ctx, body, nenv, out, d)
  end

  -- (if T A B)
  if h == SYM["if"] and is_cons(args) and is_cons(args[2]) then
    local t, a, b = args[1], args[2][1], args[2][2][1]
    local tl = compile_value(ctx, t, env, out, d)
    local r = newlocal(ctx)
    out[#out + 1] = indent(d) .. "local " .. r
    out[#out + 1] = indent(d) .. "if " .. tl .. " then"
    local abuf = {}
    local av = compile_value(ctx, a, env, abuf, d + 1)
    for _, l in ipairs(abuf) do out[#out + 1] = l end
    out[#out + 1] = indent(d + 1) .. r .. " = " .. av
    out[#out + 1] = indent(d) .. "else"
    local bbuf = {}
    local bv = compile_value(ctx, b, env, bbuf, d + 1)
    for _, l in ipairs(bbuf) do out[#out + 1] = l end
    out[#out + 1] = indent(d + 1) .. r .. " = " .. bv
    out[#out + 1] = indent(d) .. "end"
    return r
  end

  -- (= A B)
  if h == SYM["="] and is_cons(args) and is_cons(args[2]) then
    local a, b = args[1], args[2][1]
    -- a side is an engine term when it is a term variable, or a
    -- (shen.lazyderef X B) of one (compiled to LZD): upstream ec16a9f's
    -- by-hypothesis tests (= (shen.lazyderef Hyp B) ()) before descending
    local function termkind(x)
      if is_klvar(x) then return env[x.name] and env[x.name].kind end
      if is_cons(x) and x[1] == SYM["shen.lazyderef"]
         and is_cons(x[2]) and is_klvar(x[2][1]) then
        local v = env[x[2][1].name]
        return v and v.kind == "term" and "term" or nil
      end
      return nil
    end
    local akind, bkind = termkind(a), termkind(b)
    if akind == "term" or bkind == "term" then
      local al = compile_term(ctx, a, env, out, d)
      local bl = compile_term(ctx, b, env, out, d)
      return "(" .. al .. " == " .. bl .. ")"
    else
      local al = compile_value(ctx, a, env, out, d)
      local bl = compile_value(ctx, b, env, out, d)
      return "(" .. al .. " == " .. bl .. ")"
    end
  end

  -- term tests / accessors in control positions
  if h == SYM["cons?"] and is_cons(args) then
    return "(" .. compile_term(ctx, args[1], env, out, d) .. " >= CONS_BASE)"
  end
  if h == SYM["shen.pvar?"] and is_cons(args) then
    local a = compile_term(ctx, args[1], env, out, d)
    return "(" .. a .. " >= VAR_BASE and " .. a .. " < CONS_BASE)"
  end
  if h == SYM["shen.unlocked?"] then return "LOCKOPEN()" end

  -- (do (shen.incinfs) E)
  if h == SYM["do"] and is_cons(args) and is_cons(args[2]) then
    if is_cons(args[1]) and args[1][1] == SYM["shen.incinfs"] then
      out[#out + 1] = indent(d) .. "INCINFS()"
    else
      compile_value(ctx, args[1], env, out, d)
    end
    return compile_value(ctx, args[2][1], env, out, d)
  end
  if h == SYM["shen.incinfs"] then
    out[#out + 1] = indent(d) .. "INCINFS()"
    return "true"
  end

  -- (thaw X)
  if h == SYM["thaw"] and is_cons(args) then
    local x = args[1]
    if is_klvar(x) then
      local b = env[x.name]
      if b and b.kind == "static" then
        if #b.params > 0 then refuse(ctx, "thaw of parameterized static") end
        return ctx:callstatic(b, {}, env, out, d)
      end
    end
    -- THAWN counts the frame toward the engine's stack segments (#85);
    -- tail_return turns it back into a plain THAW in return position
    return "THAWN(" .. compile_value(ctx, x, env, out, d) .. ")"
  end

  -- (shen.gc B E): LIFO-pop the var allocated by the paired shen.newpv when
  -- E fails (stpart structure guarantees pairing)
  if h == SYM["shen.gc"] and is_cons(args) and is_cons(args[2]) then
    local el = compile_value(ctx, args[2][1], env, out, d)
    local r = newlocal(ctx)
    out[#out + 1] = indent(d) .. "local " .. r .. " = " .. el
    out[#out + 1] = indent(d) .. "if " .. r .. " == false then POPVAR() end"
    return r
  end

  -- (shen.bind! X Y B Cont)
  if h == SYM["shen.bind!"] and is_cons(args) then
    local a = lst2tbl(args)
    local x = compile_term(ctx, a[1], env, out, d)
    local y = compile_term(ctx, a[2], env, out, d)
    local k = compile_cont(ctx, a[4], env, out, d)
    return "BIND1(" .. x .. ", " .. y .. ", " .. k .. ")"
  end

  -- (shen.cut B L K C)
  if h == SYM["shen.cut"] and is_cons(args) then
    local a = lst2tbl(args)
    local n = compile_value(ctx, a[3], env, out, d)
    local k = compile_cont(ctx, a[4], env, out, d)
    return "CUT(" .. n .. ", " .. k .. ")"
  end

  -- (shen.unlock L K)
  if h == SYM["shen.unlock"] and is_cons(args) then
    local a = lst2tbl(args)
    local n = compile_value(ctx, a[2], env, out, d)
    return "UNLOCK(" .. n .. ")"
  end

  -- (+ K 1) — the hascut? counter bump
  if h == SYM["+"] and is_cons(args) and is_cons(args[2]) then
    local al = compile_value(ctx, args[1], env, out, d)
    local bl = compile_value(ctx, args[2][1], env, out, d)
    return "(" .. al .. " + " .. bl .. ")"
  end

  -- static invocation: (GoTo a1..ak)
  if is_klvar(h) then
    local b = env[h.name]
    if b and b.kind == "static" then
      local a, an = lst2tbl(args)
      local call_args = {}
      for i = 1, an do
        call_args[i] = compile_term(ctx, a[i], env, out, d)
      end
      return ctx:callstatic(b, call_args, env, out, d)
    end
    refuse(ctx, "application of variable " .. h.name)
  end

  -- curried static application: ((F a) b) ... — the t-star drivers apply
  -- multi-param GoTo lambdas one argument at a time
  if is_cons(h) then
    local arglists = { args }
    local cur = h
    while is_cons(cur) and is_cons(cur[1]) do
      arglists[#arglists + 1] = cur[2]
      cur = cur[1]
    end
    if is_cons(cur) and is_klvar(cur[1]) then
      local b = env[cur[1].name]
      if b and b.kind == "static" then
        arglists[#arglists + 1] = cur[2]
        local call_args = {}
        for i = #arglists, 1, -1 do
          local at = lst2tbl(arglists[i])
          for j = 1, #at do
            call_args[#call_args + 1] = compile_term(ctx, at[j], env, out, d)
          end
        end
        if #call_args == #b.params then
          return ctx:callstatic(b, call_args, env, out, d)
        end
        refuse(ctx, "curried static arity mismatch: " .. cur[1].name)
      end
    end
    refuse(ctx, "application of non-static expression")
  end

  -- goal calls + builtins: (name args... B L K C)
  if is_sym(h) then
    local a, an = lst2tbl(args)
    local nm = sname(h)
    if BUILTIN_GOALS[nm] then
      if nm == "when" then
        -- (when Test B L K C): Test is an embedded Shen expression
        local t = a[1]
        local tl
        if t == true then tl = "true"
        elseif t == false then tl = "false"
        elseif is_cons(t) and t[1] == SYM["shen.maxinfexceeded?"] then
          tl = "MAXINF()"   -- hot path: runs once per system-S call
        elseif is_cons(t) then tl = lift_guard(ctx, t, env, out, d)
        else refuse(ctx, "when test shape") end
        local k = compile_cont(ctx, a[an], env, out, d)
        local r = newlocal(ctx)
        out[#out + 1] = indent(d) .. "local " .. r .. " = false"
        out[#out + 1] = indent(d) .. "if " .. tl .. " then " .. r .. " = THAWN(" .. k .. ") end"
        return r
      elseif nm == "is" or nm == "is!" or nm == "bind" then
        local x = compile_term(ctx, a[1], env, out, d)
        local y = compile_term(ctx, a[2], env, out, d)
        local k = compile_cont(ctx, a[an], env, out, d)
        local op = (nm == "is") and "UNIFY" or (nm == "is!") and "UNIFYOC" or "BIND1"
        return op .. "(" .. x .. ", " .. y .. ", " .. k .. ")"
      elseif nm == "var?" then
        -- (var? X B L K C): E.g_var takes the uniform goal ABI
        -- (term, count, cont), so the Key must be passed through — emitting
        -- GVAR(x, k) put the continuation in the count parameter and left
        -- cont nil, crashing thawH on every SUCCEEDING varhood test.
        local x = compile_term(ctx, a[1], env, out, d)
        local nk = compile_value(ctx, a[an - 1], env, out, d)
        local k = compile_cont(ctx, a[an], env, out, d)
        return "GVAR(" .. x .. ", " .. nk .. ", " .. k .. ")"
      elseif nm == "return" then
        local x = compile_term(ctx, a[1], env, out, d)
        return "MAT(" .. x .. ")"
      elseif nm == "fork" then
        -- (fork (cons goal1 (cons goal2 ...)) B L K C): unroll statically.
        -- each goali is a call form (name args...) without the BLKC suffix
        local nk = compile_value(ctx, a[an - 1], env, out, d)
        local k = compile_cont(ctx, a[an], env, out, d)
        local kv = newlocal(ctx, "fk")
        out[#out + 1] = indent(d) .. "local " .. kv .. " = " .. k
        local r = newlocal(ctx)
        out[#out + 1] = indent(d) .. "local " .. r .. " = false"
        local lst = a[1]
        local first = true
        while is_cons(lst) and lst[1] == SYM["cons"] and is_cons(lst[2]) do
          local g = lst[2][1]
          lst = lst[2][2][1]
          if not (is_cons(g) and is_sym(g[1])) then refuse(ctx, "fork goal shape") end
          local guard = first and "" or ("if " .. r .. " == false then ")
          local gb = {}
          local gargs, gn = lst2tbl(g[2])
          local parts = {}
          for i = 1, gn do parts[i] = compile_term(ctx, gargs[i], env, gb, d + 1) end
          for _, l in ipairs(gb) do out[#out + 1] = l end
          local gname = sname(g[1])
          if BUILTIN_GOALS[gname] then refuse(ctx, "builtin inside fork") end
          out[#out + 1] = indent(d) .. guard .. r .. " = " ..
            np_ref(ctx, gname) .. "(" ..
            table.concat(parts, ", ") .. (gn > 0 and ", " or "") ..
            nk .. ", " .. kv .. ")" .. (first and "" or " end")
          first = false
        end
        return r
      elseif nm == "findall" or nm == "call" then
        local nk = compile_value(ctx, a[an - 1], env, out, d)
        local k = compile_cont(ctx, a[an], env, out, d)
        if nm == "call" then
          local g = compile_term(ctx, a[1], env, out, d)
          return "GCALL(" .. g .. ", " .. nk .. ", " .. k .. ")"
        else
          local t = compile_term(ctx, a[1], env, out, d)
          local g = compile_term(ctx, a[2], env, out, d)
          local rr = compile_term(ctx, a[3], env, out, d)
          return "GFINDALL(" .. t .. ", " .. g .. ", " .. rr .. ", " ..
                 nk .. ", " .. k .. ")"
        end
      end
    end
    -- plain goal call: last 4 args are B L K C -> (terms..., n, cont)
    if an < 4 then refuse(ctx, "goal call with <4 args: " .. nm) end
    local parts = {}
    for i = 1, an - 4 do
      parts[#parts + 1] = compile_term(ctx, a[i], env, out, d)
    end
    local n = compile_value(ctx, a[an - 1], env, out, d)
    local k = compile_cont(ctx, a[an], env, out, d)
    parts[#parts + 1] = n
    parts[#parts + 1] = k
    return np_ref(ctx, nm) .. "(" .. table.concat(parts, ", ") .. ")"
  end

  refuse(ctx, "unsupported form")
end

-- ---------------------------------------------------------------------------
-- lifting machinery (methods on ctx)
-- ---------------------------------------------------------------------------
local CtxMT = {}
CtxMT.__index = CtxMT

-- Handle constructor for k captures. NEWCONT0..16 and the varargs NEWCONTV
-- share one layout (k contiguous capbuf slots at contBase[h]). Generated
-- fixed-width constructors past 16 win in isolation but measured ~25% slower
-- on einsteins-riddle, whose wide continuations take NEWCONTV.
local function newcont_ctor(k)
  if k <= 16 then return "NEWCONT" .. k end
  return "NEWCONTV"
end

-- the handle construction for continuation function `fname` over the Lua
-- expressions `caps`
local function newcont_call(ctx, fname, caps)
  if ctx.wide and #caps > WIDE_NEWCONT then
    return "NEWCONTT(" .. fname .. ", {" .. table.concat(caps, ", ") .. "})"
  end
  local parts = { fname }
  for _, c in ipairs(caps) do parts[#parts + 1] = c end
  return newcont_ctor(#caps) .. "(" .. table.concat(parts, ", ") .. ")"
end

local function liftname(ctx, pfx)
  ctx.nlift = ctx.nlift + 1
  local fname = pfx .. ctx.nlift
  ctx.liftnames[#ctx.liftnames + 1] = fname
  if ctx.wide then return "LT." .. fname end
  return fname
end

-- closure-convert a let-bound freeze / lambda chain into a chunk-level fn.
-- A static referencing another static is fine (both are chunk-level fns):
-- the inner static's free vars are folded into THIS static's free vars so
-- they are in scope at the inner call sites.
static_fvs = function(params, body, env)
  local bound = {}
  for _, p in ipairs(params) do bound[p.name] = true end
  local fvs, fvseen, implicit = {}, {}, {}
  local function addfv(vn)
    if bound[vn] or fvseen[vn] then return end
    fvseen[vn] = true
    local outer = env[vn]
    if not outer then return end
    if outer.kind == "static" then
      for _, f in ipairs(outer.fvs) do addfv(f) end
    elseif outer.kind == "vec" or outer.kind == "lock" then
      -- engine-implicit, dropped at use sites
      implicit[vn] = outer
    else
      fvs[#fvs + 1] = vn
    end
  end
  for _, vn in ipairs(freevars(body)) do addfv(vn) end
  return fvs, implicit
end

function CtxMT.lift_static(ctx, name, params, body, env, fvs, implicit)
  if not fvs then fvs, implicit = static_fvs(params, body, env) end
  local fname = liftname(ctx, "LF")
  local st = { kind = "static", fn = fname, params = params, fvs = fvs,
               body = body, env = env }
  -- emit the lifted definition; statics resolve through to chunk scope.
  -- The vec/lock params keep their kinds so a misuse refuses exactly as it
  -- would have in the enclosing env.
  local penv = setmetatable({}, { __index = function(_, k)
    local b = env[k]
    if b and b.kind == "static" then return b end
    return nil
  end })
  for vn, b in pairs(implicit) do penv[vn] = b end
  local sig = {}
  for i, p in ipairs(params) do
    sig[#sig + 1] = "p" .. i
    penv[p.name] = { lua = "p" .. i, kind = "term" }
  end
  if ctx.wide and #params + #fvs > WIDE_CAPS then
    st.wide = true
    sig[#sig + 1] = "T"
    for i, vn in ipairs(fvs) do
      penv[vn] = { lua = "T[" .. i .. "]", kind = env[vn].kind }
    end
  else
    for i, vn in ipairs(fvs) do
      sig[#sig + 1] = "fv" .. i
      penv[vn] = { lua = "fv" .. i, kind = env[vn].kind }
    end
  end
  local fbuf = {}
  local saved_loc = ctx.fnloc
  ctx.fnloc = #sig
  local fval = compile_value(ctx, body, penv, fbuf, 1)
  ctx.fnloc = saved_loc
  local def = { fname .. " = function(" .. table.concat(sig, ", ") .. ")" }
  for _, l in ipairs(fbuf) do def[#def + 1] = l end
  def[#def + 1] = "  return " .. tail_return(fval)
  def[#def + 1] = "end"
  ctx.buf[#ctx.buf + 1] = table.concat(def, "\n")
  return st
end

-- direct invocation of a static (thaw GoTo / (GoTo a b))
function CtxMT.callstatic(ctx, st, call_args, env, out, d)
  local parts, fvp = {}, {}
  for _, a in ipairs(call_args) do parts[#parts + 1] = a end
  for _, vn in ipairs(st.fvs) do
    local b = env[vn]
    if not b then refuse(ctx, "static fv out of scope: " .. vn) end
    fvp[#fvp + 1] = b.lua
  end
  if st.wide then
    parts[#parts + 1] = "{" .. table.concat(fvp, ", ") .. "}"
  else
    for _, l in ipairs(fvp) do parts[#parts + 1] = l end
  end
  return st.fn .. "(" .. table.concat(parts, ", ") .. ")"
end

-- (freeze E) in continuation position -> lifted cont fn + newcontN handle.
-- All captures must be numbers (term/count/cont/result-kind locals).
function CtxMT.lift_cont(ctx, body, env, out, d)
  local fname = liftname(ctx, "LK")
  local fvs = {}
  for _, vn in ipairs(freevars(body)) do
    if env[vn] then fvs[#fvs + 1] = vn end
  end
  -- statics referenced from the cont body are chunk-level fns whose OWN free
  -- vars must also be captured
  local capture, statics, seen, implicit = {}, {}, {}, {}
  local function addcap(vn)
    if seen[vn] then return end
    seen[vn] = true
    local b = env[vn]
    if b.kind == "static" then
      statics[vn] = b
      for _, f in ipairs(b.fvs) do addcap(f) end
    elseif b.kind == "vec" or b.kind == "lock" then
      -- the prolog vector / lock vector are engine-implicit: dropped at
      -- every use site, so never captured
      implicit[vn] = b
    else
      capture[#capture + 1] = vn
    end
  end
  for _, vn in ipairs(fvs) do addcap(vn) end

  local penv = setmetatable({}, { __index = function(_, k)
    -- statics resolve through to chunk scope
    local b = env[k]
    if b and b.kind == "static" then return b end
    return nil
  end })
  for vn, b in pairs(implicit) do penv[vn] = b end
  local fbuf = {}
  local decls = {}
  local wide = ctx.wide and #capture > WIDE_CAPS
  for i, vn in ipairs(capture) do
    if wide then
      penv[vn] = { lua = "CAPREF(base, " .. (i - 1) .. ")", kind = env[vn].kind }
    else
      local lv = "c" .. i
      decls[#decls + 1] = "local " .. lv .. " = CAPREF(base, " .. (i - 1) .. ")"
      penv[vn] = { lua = lv, kind = env[vn].kind }
    end
  end
  local saved_loc = ctx.fnloc
  ctx.fnloc = (wide and 0 or #capture) + 2
  local fval = compile_value(ctx, body, penv, fbuf, 1)
  ctx.fnloc = saved_loc
  local def = { fname .. " = function(base, h)" }
  for _, l in ipairs(decls) do def[#def + 1] = "  " .. l end
  for _, l in ipairs(fbuf) do def[#def + 1] = l end
  def[#def + 1] = "  return " .. tail_return(fval)
  def[#def + 1] = "end"
  ctx.buf[#ctx.buf + 1] = table.concat(def, "\n")

  local caps = {}
  for _, vn in ipairs(capture) do caps[#caps + 1] = env[vn].lua end
  return newcont_call(ctx, fname, caps)
end

-- a zero-param static used as a continuation value: wrap into a handle
function CtxMT.mkhandle(ctx, st, out, d)
  -- captures = the static's free vars (numbers). A consume helper for a
  -- sequent premise closes over two locals per premise variable plus the
  -- assumption and the engine temps (2*N+5), so six premises already need
  -- 17. The width must not be capped: refusing leaves NativePred[name]
  -- unset while the already-translated caller still calls it.
  local fname = liftname(ctx, "LH")
  local decls, caps = {}, {}
  local args = {}
  for i, vn in ipairs(st.fvs) do
    if st.wide then
      args[#args + 1] = "CAPREF(base, " .. (i - 1) .. ")"
    else
      decls[#decls + 1] = "  local c" .. i .. " = CAPREF(base, " .. (i - 1) .. ")"
      args[#args + 1] = "c" .. i
    end
    caps[#caps + 1] = st.env[vn].lua
  end
  local call_args = table.concat(args, ", ")
  if st.wide then call_args = "{" .. call_args .. "}" end
  local def = { fname .. " = function(base, h)" }
  for _, l in ipairs(decls) do def[#def + 1] = l end
  def[#def + 1] = "  return " .. st.fn .. "(" .. call_args .. ")"
  def[#def + 1] = "end"
  ctx.buf[#ctx.buf + 1] = table.concat(def, "\n")
  return newcont_call(ctx, fname, caps)
end

-- ---------------------------------------------------------------------------
-- top-level: translate a (define Name P1..Pk B L K C -> Body) form
-- ---------------------------------------------------------------------------
local CHUNK_PREAMBLE = [[
local E, NP, F, MAT, IMP = ...
local CONS, CAR, CDR, LZD = E.cons, E.car, E.cdr, E.lazyderef
local NEWVAR, POPVAR = E.newvar, E.popvar
local UNIFY, UNIFYOC, BIND1 = E.unify, E.unify_oc, E.bind1
local EQTERM = E.eqterm
local MISS = E.native_miss
local CUT, UNLOCK, LOCKOPEN = E.cut, E.unlock, E.lock_is_open
local INCINFS, THAW, THAWN, CAPREF = E.incinfs, E.thawH, E.thawN, E.capref
local GVAR, GCALL, GFINDALL = E.g_var, E.g_call, E.g_findall
local NEWCONT0, NEWCONT1, NEWCONT2, NEWCONT3, NEWCONT4 =
  E.newcont0, E.newcont1, E.newcont2, E.newcont3, E.newcont4
local NEWCONT5, NEWCONT6, NEWCONT7, NEWCONT8 =
  E.newcont5, E.newcont6, E.newcont7, E.newcont8
local NEWCONT9, NEWCONT10, NEWCONT11, NEWCONT12 =
  E.newcont9, E.newcont10, E.newcont11, E.newcont12
local NEWCONT13, NEWCONT14, NEWCONT15, NEWCONT16 =
  E.newcont13, E.newcont14, E.newcont15, E.newcont16
local NEWCONTV = E.newcontV
local MAXINF = E.maxinf_exceeded
local VAR_BASE, CONS_BASE = E.VAR_BASE, E.CONS_BASE
]]

-- translate_core: shared by defprolog define-forms and the t-star driver
-- defuns. `allparams` is the full parameter list whose LAST FOUR entries are
-- the Vec / Lock / Count / Cont gensyms (the uniform CPS goal ABI).
-- mode: false, "split" (LET_SPLIT_LOCALS), or "wide" (see WIDE_CAPS)
local function translate_once(name, allparams, body, mode)
  local np = #allparams
  assert(np >= 4, "prolog fn must have at least the B L K C params")
  local nparams = np - 4
  local Bv, Lv, Kv, Cv = allparams[np - 3], allparams[np - 2],
                         allparams[np - 1], allparams[np]

  local ctx = setmetatable({
    buf = {}, nlift = 0, nlocal = 0, fail = {}, liftnames = {}, callees = {},
    fnloc = nparams + 2, split = mode and true or false, wide = mode == "wide",
  }, CtxMT)

  local env = {}
  local sig = {}
  for i = 1, nparams do
    local pv = allparams[i]
    sig[#sig + 1] = "a" .. i
    env[pv.name] = { lua = "a" .. i, kind = "term" }
  end
  sig[#sig + 1] = "n"
  sig[#sig + 1] = "cont"
  env[Bv.name] = { lua = "B_UNUSED", kind = "vec" }
  env[Lv.name] = { lua = "L_UNUSED", kind = "lock" }
  env[Kv.name] = { lua = "n", kind = "count" }
  env[Cv.name] = { lua = "cont", kind = "cont" }

  local mainbuf = {}
  local ok, val = pcall(compile_value, ctx, body, env, mainbuf, 1)
  if not ok then
    if val == ctx.fail then
      return nil, ctx.failed
    end
    return nil, tostring(val)
  end

  local src = { CHUNK_PREAMBLE }
  if ctx.wide then
    src[#src + 1] = "local NEWCONTT, CONSL = E.newcontT, E.cons_list\nlocal LT = {}"
  else
    if #ctx.liftnames > 150 then
      return nil, "too many lifted functions (" .. #ctx.liftnames .. ")", nil,
             "too many lifted functions"
    end
    if #ctx.liftnames > 0 then
      src[#src + 1] = "local " .. table.concat(ctx.liftnames, ", ")
    end
  end
  for _, def in ipairs(ctx.buf) do src[#src + 1] = def end
  src[#src + 1] = "return function(" .. table.concat(sig, ", ") .. ")"
  for _, l in ipairs(mainbuf) do src[#src + 1] = l end
  src[#src + 1] = "  return " .. tail_return(val)
  src[#src + 1] = "end"
  local source = table.concat(src, "\n")

  local chunk, err = loadstring(source, "@prolog:" .. name)
  if not chunk then
    return nil, "luagen: " .. tostring(err) .. "\n" .. source, nil, err
  end
  local fn = chunk(E, NP, F, E.materialize, E.import_cached)
  return fn, nil, source, nil, ctx.callees
end

-- Let-chain splitting (see compile_value) costs a call per split point, so
-- it is only used when the unsplit chunk exceeds Lua's local-variable cap.
-- The wide shape (see WIDE_CAPS) is the last resort, for what splitting
-- alone cannot fit.
local function width_error(lerr)
  if not lerr then return false end
  lerr = tostring(lerr)
  return lerr:find("local variables", 1, true) ~= nil
      or lerr:find("upvalues", 1, true) ~= nil
      or lerr:find("too complex", 1, true) ~= nil
      or lerr:find("too many lifted functions", 1, true) ~= nil
end

-- Returns fn, err, src, callees (the set of predicate names fn calls).
local function translate_core(name, allparams, body)
  local fn, err, src, lerr, callees = translate_once(name, allparams, body, false)
  if lerr and tostring(lerr):find("local variables", 1, true) then
    fn, err, src, lerr, callees = translate_once(name, allparams, body, "split")
  end
  if width_error(lerr) then
    fn, err, src, lerr, callees = translate_once(name, allparams, body, "wide")
  end
  return fn, err, src, callees
end
M.translate_core = translate_core

-- translate a (define Name P1..Pk B L K C -> Body) form (defprolog output)
local function translate(name, defineForm)
  local parts = lst2tbl(defineForm)
  assert(parts[1] == SYM["define"], "not a define form")
  local arrow
  for i = 3, #parts do
    if parts[i] == SYM["->"] then arrow = i; break end
  end
  assert(arrow and arrow >= 7, "malformed prolog define")
  local body = parts[arrow + 1]
  local allparams = {}
  for i = 3, arrow - 1 do allparams[#allparams + 1] = parts[i] end
  return translate_core(name, allparams, body)
end

-- translate a (defun name (p1..pk V L K C) body) form (the t-star drivers)
function M.translate_defun(defunForm)
  local parts = lst2tbl(defunForm)
  assert(parts[1] == SYM["defun"], "not a defun")
  local name = sname(parts[2])
  local allparams = lst2tbl(parts[3])
  local body = parts[4]
  local fn, err, src, callees = translate_core(name, allparams, body)
  return fn, err, src, name, callees
end

-- ---------------------------------------------------------------------------
-- runtime support: import with identity pvar mapping (materialize . import
-- must be the identity on arena terms)
-- ---------------------------------------------------------------------------
function M.import_value(x)
  return E.import(x, E.identity_varmap)
end

-- ---------------------------------------------------------------------------
-- registry + wrapper
-- ---------------------------------------------------------------------------
M.registry = {}     -- name -> { form=..., fn=..., err=..., src=... }

-- LAZY translation: registration just records the define form; the actual
-- KL->Lua translation (incl. guard-defun evals) runs on FIRST NativePred
-- dispatch via NP's __index. The suite compiles hundreds of datatypes it
-- never typechecks with — eager translation made the full suite slower.
local function register(namesym, defineForm)
  local name = sname(namesym)
  M.registry[name] = { form = defineForm }
  rawset(NP, name, nil)   -- invalidate any previous (re)definition
end

local function force_translate(name)
  local r = M.registry[name]
  if not r or r.done then return r and r.fn end
  r.done = true
  local fn, err, src = translate(name, r.form)
  r.fn, r.err, r.src = fn, err, src
  if not fn and os.getenv("SHEN_PROLOG_DEBUG") then
    io.stderr:write("native prolog compile failed for ", name, ": ",
                    tostring(err), "\n")
  end
  return fn
end
M.force_translate = force_translate

-- ---------------------------------------------------------------------------
-- native query routing for prolog?
-- ---------------------------------------------------------------------------
local function body_pred_names(body)
  -- returns list of predicate-name strings, or nil if the body is not
  -- natively routable (call/findall present, or non-cons literal)
  local names = {}
  local l = body
  while is_cons(l) do
    local lit = l[1]
    if lit == SYM["!"] then
      -- fine
    elseif is_cons(lit) and is_sym(lit[1]) then
      local nm = sname(lit[1])
      if nm == "call" or nm == "findall" then return nil end
      if not BUILTIN_GOALS[nm] then names[#names + 1] = nm end
    else
      return nil
    end
    l = l[2]
  end
  return names
end

-- Native query code can represent a concrete predicate goal as a tagged
-- structure. A dynamic (call/findall) goal is a Shen value that may be a
-- closure or a partially applied function instead. If either form occurs
-- anywhere below the query body, keep the portable CPS expansion. Looking
-- only at top-level literals let a redefined wrapper route such a value into
-- E.g_call, which correctly rejected it as "not a structure" but lost the
-- query's legacy fallback.
local function has_dynamic_goal(x)
  if not is_cons(x) then return false end
  if is_sym(x[1]) and (x[1] == SYM["call"] or x[1] == SYM["findall"]) then
    return true
  end
  return has_dynamic_goal(x[1]) or has_dynamic_goal(x[2])
end

local function has_dynamic_reachable(name, seen)
  seen = seen or {}
  if seen[name] then return false end
  seen[name] = true
  local r = M.registry[name]
  if not r then return false end
  if has_dynamic_goal(r.form) then return true end
  local function visit(x)
    if not is_cons(x) then return false end
    if is_sym(x[1]) then
      local n = sname(x[1])
      if n ~= name and has_dynamic_reachable(n, seen) then return true end
    end
    return visit(x[1]) or visit(x[2])
  end
  return visit(r.form)
end

local query_runners = {}   -- arity -> F name
local bootstrapping = 0    -- >0 while inside (bootstrap ...): emit portable KL

local function native_query_expansion(body)
  if has_dynamic_goal(body) then return nil end
  local names = body_pred_names(body)
  if not names then return nil end
  for _, nm in ipairs(names) do
    if not NP[nm] then return nil end
    if has_dynamic_reachable(nm) then return nil end
  end
  local received = lst2tbl(F["shen.received"](body))
  if #received > 3 then return nil end
  -- synthetic one-clause predicate:  qname Rec1..Reck <-- body ;
  local qsym = F["gensym"](SYM["shen.lua-query"])
  local toks = NIL
  toks = R.cons(SYM[";"], toks)
  local bl = lst2tbl(body)
  for i = #bl, 1, -1 do toks = R.cons(bl[i], toks) end
  toks = R.cons(SYM["<--"], toks)
  for i = #received, 1, -1 do toks = R.cons(received[i], toks) end
  -- run the legacy compiler (through the wrapper -> native registration)
  F["shen.compile-prolog"](qsym, toks)
  local qname = sname(qsym)
  if not NP[qname] then return nil end
  -- expansion: (shen.lua-run-queryK "qname" Rec1 .. Reck)
  local runner = query_runners[#received]
  local form = NIL
  for i = #received, 1, -1 do form = R.cons(received[i], form) end
  form = R.cons(qname, form)
  form = R.cons(R.intern(runner), form)
  return form
end

local function run_query(qname, ...)
  local fn = NP[qname]
  if not fn then error("native prolog query lost: " .. qname) end
  local q = E.query_begin()
  local done = E.newcont0(function() return true end)
  local nargs = select("#", ...)
  local ok, r
  if nargs == 0 then
    ok, r = pcall(fn, 0, done)
  elseif nargs == 1 then
    ok, r = pcall(fn, M.import_value((...)), 0, done)
  elseif nargs == 2 then
    local x, y = ...
    ok, r = pcall(fn, M.import_value(x), M.import_value(y), 0, done)
  else
    local x, y, z = ...
    ok, r = pcall(fn, M.import_value(x), M.import_value(y),
                  M.import_value(z), 0, done)
  end
  E.query_end(q)
  if not ok then error(r, 0) end
  return r
end

-- ---------------------------------------------------------------------------
-- engine builtins that need the dispatch table: call / findall
-- ---------------------------------------------------------------------------
local function install_dispatch_builtins()
  -- (call G ...): G derefs to a list term (pred a1..ak) -> NativePred dispatch
  function E.g_call(g, n, cont)
    local d = E.lazyderef(g)
    if not (d >= E.CONS_BASE) then
      error("native call: goal is not a structure")
    end
    local head = E.lazyderef(E.car(d))
    local hv = E.atomval(head)
    if getmt(hv) ~= Symbol then
      error("native call: goal head is not a symbol")
    end
    local fn = NP[hv.name]
    if not fn then E.native_miss(hv.name) end
    local args, an = {}, 0
    local rest = E.lazyderef(E.cdr(d))
    while rest >= E.CONS_BASE do
      an = an + 1; args[an] = E.car(rest)
      rest = E.lazyderef(E.cdr(rest))
    end
    E.incinfs()
    if an == 0 then return fn(n, cont)
    elseif an == 1 then return fn(args[1], n, cont)
    elseif an == 2 then return fn(args[1], args[2], n, cont)
    elseif an == 3 then return fn(args[1], args[2], args[3], n, cont)
    elseif an == 4 then return fn(args[1], args[2], args[3], args[4], n, cont)
    else return fn(unpack(args, 1, an), n, cont) end
  end

  -- (findall Template Goal Result ...): enumerate all solutions of Goal,
  -- collecting (materialized) Template instances in reverse discovery order
  -- (matching legacy shen.overbind's prepend), then is! Result.
  function E.g_findall(tmpl, goal, result, n, cont)
    local sols, ns = {}, 0
    local collector = E.newcont0(function()
      ns = ns + 1
      sols[ns] = E.materialize(tmpl)
      return false   -- force backtracking to enumerate everything
    end)
    E.g_call(goal, n, collector)
    -- build the (reversed) solution list as a Shen value, import, unify
    local acc = NIL
    for i = 1, ns do acc = R.cons(sols[i], acc) end
    return E.unify_oc(result, M.import_value(acc), cont)
  end
end

-- ---------------------------------------------------------------------------
-- install
-- ---------------------------------------------------------------------------
function M.install(Pmod, Emod)
  P, E = Pmod, Emod
  F = P.F
  NP = E.NativePred
  M.NP = NP

  -- popvar for the translated shen.gc
  if not E.popvar then
    error("prolog_engine must expose popvar")
  end

  install_dispatch_builtins()

  -- NP lazily translates registered predicates on first dispatch
  setmetatable(NP, { __index = function(t, name)
    local fn = force_translate(name)
    rawset(t, name, fn)   -- cache (nil stays a miss; registry marks done)
    return fn
  end })

  -- wrapper: dual registration (record only; translation deferred)
  local orig_cp = F["shen.compile-prolog"]
  if not orig_cp then error("shen.compile-prolog not loaded yet") end
  F["shen.compile-prolog"] = function(namesym, clauses)
    local defineForm = orig_cp(namesym, clauses)
    register(namesym, defineForm)
    return defineForm
  end
  P.FA[F["shen.compile-prolog"]] = 2

  -- query runners (arity-specific so KL call sites compile to direct calls)
  for k = 0, 3 do
    local fname = "shen.lua-run-query" .. k
    query_runners[k] = fname
    F[fname] = function(qname, ...) return run_query(qname, ...) end
    P.FA[F[fname]] = k + 1
    C.ARITY[fname] = k + 1
  end

  -- prolog? routing (unless disabled)
  if os.getenv("SHEN_PROLOG_NATIVE") ~= "off" then
    local orig_callp = F["shen.call-prolog"]
    if orig_callp then
      F["shen.call-prolog"] = function(body)
        -- compile-to-file (bootstrap): the native expansion is a port-local
        -- hook — (shen.lua-run-queryK "qname" ...) plus a Lua-side registry
        -- entry — and does not survive as self-contained KL. Emit the
        -- kernel's portable CPS expansion instead.
        if bootstrapping > 0 then return orig_callp(body) end
        local ok, expansion = pcall(native_query_expansion, body)
        if ok and expansion then return expansion end
        return orig_callp(body)
      end
      P.FA[F["shen.call-prolog"]] = 1
    end

    -- (bootstrap "f.shen") writes f.kl; macroexpansion (incl. shen.call-prolog
    -- for prolog?) runs inside its read-file, so gating its dynamic extent
    -- keeps the emitted KL portable while in-process eval/load keep the
    -- native fast path.
    local orig_bootstrap = F["bootstrap"]
    if orig_bootstrap then
      F["bootstrap"] = function(file)
        bootstrapping = bootstrapping + 1
        local ok, r = pcall(orig_bootstrap, file)
        bootstrapping = bootstrapping - 1
        if not ok then error(r, 0) end
        return r
      end
      P.FA[F["bootstrap"]] = 1
    end
  end

  M.run_query = run_query
end

return M
