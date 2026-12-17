-- compiler.lua : compile KLambda forms to Lua source, then load().
-- Strategy: statement-based codegen.  `ctail` emits statements ending in a
-- `return` (or native if/elseif), so function bodies use real Lua control flow
-- and real tail calls (LuaJIT does proper TCO).  `cexpr` emits a Lua expression,
-- wrapping control forms in an IIFE only when used in value (non-tail) position.

local R = require("runtime")
local cons, is_cons, NIL = R.cons, R.is_cons, R.NIL
local is_symbol = R.is_symbol

local C = {}

-- list helpers over runtime cons
local function car(x) return x[1] end
local function cdr(x) return x[2] end
local function to_array(lst)
  local a = {}
  while is_cons(lst) do a[#a+1] = lst[1]; lst = lst[2] end
  return a
end
local function len(lst)
  local n = 0; while is_cons(lst) do n = n + 1; lst = lst[2] end; return n
end

-- ------------------------------------------------------------------
-- arity registry shared with runtime via the env table passed to load()
-- ------------------------------------------------------------------
C.ARITY = {}    -- function-name -> arity (known defuns + primitives)
C.DIRECT = {}   -- function-name -> ENV helper for compose-facing Lua calls
C.DIRECT_ENV = {} -- ENV helper -> function name, preventing accidental aliasing

local LUA_KEYWORDS = {
  ["and"]=true,["break"]=true,["do"]=true,["else"]=true,["elseif"]=true,
  ["end"]=true,["false"]=true,["for"]=true,["function"]=true,["goto"]=true,
  ["if"]=true,["in"]=true,["local"]=true,["nil"]=true,["not"]=true,
  ["or"]=true,["repeat"]=true,["return"]=true,["then"]=true,["true"]=true,
  ["until"]=true,["while"]=true,
}

-- Register a primitive whose compiled calls may bypass the Shen function table.
-- The helper name is an ENV key and is captured as a chunk local by cdefun.
-- This is deliberately opt-in. Ordinary F[name] calls retain late binding and
-- redefinition semantics.
function C.register_direct(name, env_name, arity)
  assert(type(name) == "string" and type(env_name) == "string")
  assert(env_name:match("^[A-Za-z_][A-Za-z0-9_]*$") and not LUA_KEYWORDS[env_name],
    "direct helper must be a non-keyword Lua identifier")
  local prior = C.DIRECT_ENV[env_name]
  local prior_direct = prior and C.DIRECT[prior]
  assert(not prior or prior == name or (prior_direct and prior_direct.env == env_name
    and prior_direct.arity == arity), "direct helper name collision: " .. env_name)
  local old = C.DIRECT[name]
  assert(not old or old.env == env_name,
    "direct primitive cannot be rebound to another helper: " .. name)
  C.DIRECT[name] = { env = env_name, arity = arity }
  C.DIRECT_ENV[env_name] = name
  if arity ~= nil then C.ARITY[name] = arity end
end

-- ------------------------------------------------------------------
-- Lua string literal escaping
-- ------------------------------------------------------------------
local function qstr(s)
  return string.format("%q", s)
end

-- compile-time gensym for Lua locals
local gsn = 0
local function gen(prefix) gsn = gsn + 1; return (prefix or "t") .. gsn end

-- ------------------------------------------------------------------
-- Compilation context (module-global; we never compile in parallel).
--
-- For a single `defun` body, we hoist every `(freeze ...)` closure to a flat
-- list at the top of the impl function. Reason: KLambda emitted by the Shen
-- Prolog compiler (e.g. einsteins-riddle, t-star) chains 60+ continuation
-- closures inside argument positions; naive codegen would nest 60+ Lua
-- `function() ... end` bodies, which LuaJIT's parser rejects with "chunk has
-- too many syntax levels".
--
-- The trick:
--   * Each freeze body is compiled with its free variables abstracted as
--     parameters: `kbody[N] = function(cap1, cap2, ...) return BODY end`.
--     These bodies are emitted as a flat sequence inside the impl function.
--   * At each freeze occurrence, we emit `BIND(kbody[N], cap1, cap2, ...)` --
--     a plain call, no nested `function` literal at the use site. BIND is a
--     runtime helper that snapshots the captures and returns a 0-arity thunk.
--
-- This decouples freeze definitions from the surrounding `let` block scope,
-- so we don't need per-defun forward declarations of every let-var (which
-- would blow Lua's per-function 200-local limit on the larger t-star defun).
-- ------------------------------------------------------------------
local CTX  -- nil outside a defun compile; otherwise a fresh table per defun.

-- Self-tail-call -> loop lowering state. Non-nil only while compiling a defun
-- body whose direct tail self-calls may be lowered to a loop continue:
--   { name = <defun name>, arity = N, lnames = {param locals}, used = bool }
-- When a tail-position call (NAME a1..aN) matches name+exact arity, ctail
-- emits `p1, ..., pN = e1, ..., eN; goto tco` instead of a tail call, and
-- cdefun wraps the body in `while true do ... ::tco:: end`. Lua's multiple
-- assignment evaluates every RHS before assigning, so (f Y X)-style swaps are
-- handled without explicit temps (and we add zero locals toward the 200-local
-- limit). MUST be cleared while compiling any body that is hoisted into a
-- separate Lua function (KC bodies, the no-CTX IIFE fallback) — a `goto`
-- there would cross a function boundary and fail to parse.
local SELF

-- Factoriser failure-continuations (S37+):
--   (let G (freeze E) ... (thaw G) ...)
-- Lowered when G is only thawed and never escapes (Astra/port-performance.md).
-- Unique thaw: compile E at the thaw site (delayed eval, no BIND).
-- Several tail thaws: one shared ::fail:: + goto (LuaJIT; PUC 5.1 keeps BIND).
-- Nested KC/IIFE functions see only `inline` records (goto cannot cross).
local CONT = {}

-- The lowering emits `goto`/labels, which PUC Lua 5.1 cannot parse (goto is
-- 5.2+/LuaJIT). Feature-detect once; without it every defun simply keeps the
-- proper-tail-call form (correctness identical -- this is a perf-only lever).
local HAS_GOTO = (loadstring or load)("do goto tco ::tco:: end") ~= nil

-- Tail recursion modulo cons (see TRMC above try_self_tail). SHEN_TRMC=off
-- keeps ordinary codegen, for A/B measurement; C.TRMC is read per defun, so
-- an in-process A/B (bench/list_builders_ab.lua) can flip it too.
C.TRMC = os.getenv("SHEN_TRMC") ~= "off"

local function new_ctx()
  -- cbodies: hoisted bodies (both `freeze` bodies and value-position control
  --          forms), emitted into a single `KC` table at *chunk* scope (built
  --          once at load). Each is a constant function abstracting its free
  --          vars as params, so it never captures an impl-local as an upvalue
  --          (which would force a per-call FNEW). freeze use sites wrap KC[i]
  --          with BIND (snapshotting captures into a thunk); control forms just
  --          call KC[i] directly.
  return { cbodies = {} }
end

-- Collect the free variables of a form: KL names that appear as symbols in
-- the form, are bound in the outer `env`, and are NOT shadowed by inner
-- `let` / `lambda` bindings of the same name.
local function collect_free(form, env, bound, acc)
  if not is_cons(form) then
    if is_symbol(form) and env[form.name] and not bound[form.name] then
      acc[form.name] = true
    end
    return
  end
  local head = form[1]
  if is_symbol(head) and not env[head.name] then
    local op = head.name
    if op == "let" then
      local var = car(cdr(form)).name
      local val = car(cdr(cdr(form)))
      local body = car(cdr(cdr(cdr(form))))
      collect_free(val, env, bound, acc)
      local nb = {}; for k in pairs(bound) do nb[k] = true end; nb[var] = true
      collect_free(body, env, nb, acc)
      return
    elseif op == "lambda" then
      local var = car(cdr(form)).name
      local body = car(cdr(cdr(form)))
      local nb = {}; for k in pairs(bound) do nb[k] = true end; nb[var] = true
      collect_free(body, env, nb, acc)
      return
    end
  end
  local cur = form
  while is_cons(cur) do
    collect_free(cur[1], env, bound, acc)
    cur = cur[2]
  end
end


-- Loop-lowering safety scan: a lowered function's param locals MUTATE on each
-- iteration, so anything that captures a param BY REFERENCE and can outlive
-- the iteration would observe iteration N+1's values from a closure created in
-- iteration N. The only such construct in this codegen is `lambda` -> MKFUN,
-- whose Lua function literal captures impl locals as upvalues. Everything else
-- is immune:
--   * freeze       -> BIND(KC[i], caps...) snapshots capture VALUES at creation
--   * value-position control forms -> KC[i](caps...) called immediately
--   * trap-error / do-IIFE inline closures execute synchronously, before any
--     further mutation of the params
--   * let-locals are declared INSIDE the `while` block, so Lua closes upvalues
--     over them at each iteration's end (fresh per iteration)
-- So: refuse lowering iff some lambda in the body (outside freeze bodies) has
-- a param among its free variables. `env` is the param env (name -> truthy),
-- `bound` tracks shadowing let/lambda binders, mirroring collect_free.
local function lambda_captures_param(form, env, bound)
  if not is_cons(form) then return false end
  local head = form[1]
  if is_symbol(head) and not env[head.name] then
    local op = head.name
    if op == "freeze" then
      return false
    elseif op == "lambda" then
      -- collect_free over the whole lambda form sees through nested binders,
      -- so a hit at any depth inside this lambda is caught here.
      local fv = {}
      collect_free(form, env, bound, fv)
      return next(fv) ~= nil
    elseif op == "let" then
      local var = car(cdr(form)).name
      local val = car(cdr(cdr(form)))
      local body = car(cdr(cdr(cdr(form))))
      if lambda_captures_param(val, env, bound) then return true end
      local nb = {}; for k in pairs(bound) do nb[k] = true end; nb[var] = true
      return lambda_captures_param(body, env, nb)
    end
  end
  local cur = form
  while is_cons(cur) do
    if lambda_captures_param(cur[1], env, bound) then return true end
    cur = cur[2]
  end
  return false
end

-- Pure-tail-recursion scan: lowering only pays when the function becomes a
-- REAL loop, with no residual recursion left inside the loop body. A mixed
-- function (tak/ackermann shape: the tail self-call's arguments themselves
-- recurse, or another branch recurses non-tail) REGRESSES under lowering --
-- LuaJIT traces a self-tail-call chain well, but a loop whose body re-enters
-- the same function through non-tail calls keeps side-exiting the loop trace
-- (measured: tak(24,16,8) 2.1x slower when mixed-lowered). So: eligible iff
-- EVERY occurrence of the function's own name in the body is the head of a
-- direct call in TAIL position with the exact declared arity, and the
-- arguments of those calls are self-free. Any other occurrence -- bare-symbol
-- reference (value/partial application), wrong arity, a call in an argument,
-- inside lambda/freeze/trap-error or any non-tail position -- refuses
-- lowering, keeping today's codegen for the whole function. A let/lambda
-- binder that rebinds the name also refuses (the name would sometimes be a
-- variable; conservative). The tail-position map below mirrors ctail exactly:
-- if/cond results, let body, do-last, and/or second arg, type's expr.
local function contains_name(form, name)
  if is_symbol(form) then return form.name == name end
  local cur = form
  while is_cons(cur) do
    if contains_name(cur[1], name) then return true end
    cur = cur[2]
  end
  return false
end

-- `st` (optional) enables the tail-recursion-modulo-cons extension: a
-- (cons H (NAME a1..aN)) in tail position, H and the ai self-free and exact
-- arity, is accepted too and recorded as st.cons = true (see TRMC below).
local function pure_tail_self(form, name, arity, tailpos, st)
  if not is_cons(form) then
    -- a bare self-reference (value / partial application) is residual
    return not (is_symbol(form) and form.name == name)
  end
  local head = form[1]
  if is_symbol(head) then
    local op = head.name
    if st and tailpos and op == "cons" and name ~= "cons" then
      local rest = cdr(form)
      if is_cons(rest) and is_cons(cdr(rest)) and cdr(cdr(rest)) == NIL then
        local h, call = car(rest), car(cdr(rest))
        if is_cons(call) and is_symbol(car(call)) and car(call).name == name
           and not contains_name(h, name) then
          local args = to_array(cdr(call))
          if #args ~= arity then return false end
          for i = 1, #args do
            if contains_name(args[i], name) then return false end
          end
          st.cons = true
          return true
        end
      end
    end
    -- (shen.f-error NAME): the fall-through clause of every non-exhaustive
    -- `define`. NAME is data (the name printed in the error), never a call,
    -- so it is not residual recursion. Exempted for TRMC only; the plain
    -- loop lowering keeps refusing it (measured regression, see
    -- doc/PERF-URDR-RESULTS.md "Tried / not shipped").
    if st and op == "shen.f-error" then
      local rest = cdr(form)
      if is_cons(rest) and cdr(rest) == NIL and is_symbol(car(rest))
         and car(rest).name == name then
        return true
      end
    end
    if op == name then
      -- direct self-call: lowerable iff in tail position with exact arity and
      -- self-free arguments (arguments are evaluated in non-tail position)
      local args = to_array(cdr(form))
      if not tailpos or #args ~= arity then return false end
      for i = 1, #args do
        if contains_name(args[i], name) then return false end
      end
      return true
    elseif op == "if" then
      local rest = cdr(form)
      if contains_name(car(rest), name) then return false end -- test: non-tail
      local cur = cdr(rest)
      while is_cons(cur) do
        if not pure_tail_self(cur[1], name, arity, tailpos, st) then return false end
        cur = cur[2]
      end
      return true
    elseif op == "cond" then
      local cur = cdr(form)
      while is_cons(cur) do
        local cl = cur[1]
        if contains_name(car(cl), name) then return false end  -- test: non-tail
        if not pure_tail_self(car(cdr(cl)), name, arity, tailpos, st) then return false end
        cur = cur[2]
      end
      return true
    elseif op == "let" then
      local var  = car(cdr(form))
      local val  = car(cdr(cdr(form)))
      local body = car(cdr(cdr(cdr(form))))
      if is_symbol(var) and var.name == name then return false end -- rebinds it
      if contains_name(val, name) then return false end            -- val: non-tail
      return pure_tail_self(body, name, arity, tailpos, st)
    elseif op == "do" then
      local forms = to_array(cdr(form))
      for i = 1, #forms - 1 do
        if contains_name(forms[i], name) then return false end     -- non-tail
      end
      return #forms == 0 or pure_tail_self(forms[#forms], name, arity, tailpos, st)
    elseif op == "and" or op == "or" then
      local a = car(cdr(form)); local b = car(cdr(cdr(form)))
      if contains_name(a, name) then return false end              -- a: non-tail
      return pure_tail_self(b, name, arity, tailpos, st)
    elseif op == "type" then
      return pure_tail_self(car(cdr(form)), name, arity, tailpos, st)  -- ctail: tail
    elseif op == "lambda" or op == "freeze" or op == "trap-error" then
      -- separate function bodies / pcall closure: any self-ref is residual
      return not contains_name(cdr(form), name)
    end
  end
  -- generic call (or computed head): everything here is non-tail
  return not contains_name(form, name)
end

-- environment: maps KL var name -> Lua local name. Implemented as a linked
-- table of scopes for cheap shadowing.
local function extend(env, kname, lname)
  local e = {}; for k,v in pairs(env) do e[k]=v end; e[kname]=lname; return e
end

local cexpr, ctail  -- forward

-- a symbol used as a *value* (self-evaluating) -> intern at runtime
local function symlit(name) return 'S(' .. qstr(name) .. ')' end

-- Counted non-tail calls (runtime.lua stack segments, #93). LuaJIT's Lua
-- stack is fixed per coroutine, so the runtime counts the calls that keep a
-- frame on the stack and continues on a fresh coroutine stack every
-- SEG_FRAMES of them: deep non-tail recursion is then bounded by memory.
--
-- A defun whose body makes a non-tail call to anything that may run Shen
-- code counts ITSELF: impl opens with
--   local dN = SD[1]; if dN >= SEG_FRAMES then return SEG(impl, ...) end;
--   SD[1] = dN + 1
-- and every `return` of impl restores SD[1] = dN first. A tail call stays a
-- tail call: its arguments are evaluated first (hoisted into locals when
-- they make counted calls themselves), then the count is restored, then the
-- call -- so a constant-stack loop never opens a segment. A lambda body in
-- a defun counts itself the same way (counted_body). Counting in the callee
-- costs no extra Lua frame: a trampoline around every non-tail call
-- measured 15-25% slower on capcov's c-untyped workload.
--
-- The rest -- freeze bodies, TRMC step functions, lambdas outside a defun,
-- top-level chunks -- sends its non-tail calls through a vararg trampoline:
-- NT, one copy per defun (NT_SRC; a single shared one makes every nested
-- call look like recursion through one prototype to the trace recorder),
-- or the runtime's NTV outside a defun. KL primitives and system functions
-- that never call back into Shen code (LEAF) are not counted.
local SEG_FRAMES = 160   -- runtime.lua M.seg.FRAMES
C.SEG_FRAMES = SEG_FRAMES
local NT_SRC = "local NT = function(f, ...) "
  .. "local d = SD[1]; if d < " .. SEG_FRAMES .. " then SD[1] = d + 1; "
  .. "local r = f(...); SD[1] = d; return r end; return SEG(f, ...) end; "
-- NTCOUNT: counted non-tail calls compiled so far (to ask whether a piece of
-- code made any). CNT: nil where calls go through the trampoline; otherwise
-- { owner = <the counting defun>, ret = <its returns restore the count> }
-- (ret is false in a value-position control form's KC body, which runs
-- inside the defun's frame but returns to it).
local NTCOUNT = 0
local CNT = nil
-- TCOUNT: tail calls compiled so far that may run Shen code. A KC body
-- making one is still a frame held by its caller (see the control-form case
-- of cexpr).
local TCOUNT = 0
local LEAF = {}
for _, n in ipairs({
  "cons", "hd", "tl", "cons?", "+", "-", "*", "/", ">", "<", ">=", "<=",
  "number?", "string?", "symbol?", "boolean?", "empty?", "absvector?",
  "absvector", "<-address", "address->", "intern", "str", "cn", "pos",
  "tlstr", "string->n", "n->string", "value", "set", "simple-error",
  "error-to-string", "get-time", "@p", "@s", "@v", "fst", "snd", "tuple?",
  "integer?", "vector", "variable?", "shen.incinfs", "=",
  -- system functions (protected from redefinition) that take no function
  -- argument; one that recurses deeply in KL counts its own frames
  "hash", "<-vector", "vector->", "length", "append", "reverse", "element?",
  "assoc", "explode", "concat", "nth", "sum", "head", "tail", "limit",
  "difference", "union", "intersection", "occurrences", "subst", "==",
  "fail", "get", "put", "unput", "hdstr", "string->symbol", "pr",
}) do LEAF[n] = true end
local sink_branch  -- fwd (count sinking)
local function nt_call(fexpr, argstr, n)
  NTCOUNT = NTCOUNT + 1
  if CNT then
    CNT.owner.used = true
    return fexpr .. "(" .. (n > 0 and argstr or "") .. ")"
  end
  local nt = "NTV("
  if CTX then CTX.nt = true; nt = "NT(" end
  return nt .. fexpr .. (n > 0 and (", " .. argstr) or "") .. ")"
end

-- `return EXPR` of the Lua function being compiled. In a counting defun the
-- count is restored first; `calls` (EXPR made counted calls) evaluates EXPR
-- before the restore.
local function ret(expr, calls)
  if not (CNT and CNT.ret) then return "return " .. expr end
  if calls then
    return "do local r = " .. expr .. "; " .. CNT.owner.tok .. "return r end"
  end
  return CNT.owner.tok .. "return " .. expr
end

-- set by ccall for a tail call whose arguments were hoisted (see ccall)
local TAILPRE = nil

-- A call (NAME a1..an) whose callee arity is unknown at compile time -- in
-- practice a forward reference to a function defined later in the same file,
-- since each toplevel `define` is compiled on its own. The generic form,
-- APP(S(name), ...), interns the name, takes APP's symbol slow path and
-- re-dispatches through a vararg call on every execution; a hot Shen helper
-- written above its callees ran ~50x slower than the same call to an
-- already-defined function (issue #66: tla.shen's hash, 2.3 us per 5-step
-- reduce). CALLn looks up F[name] at call time, calls it directly when its
-- runtime arity is n (or unrecorded, APP's own "assume exact" rule), and
-- otherwise falls back to exactly the old APP(S(name), ...) path -- so
-- partial / over-application, redefinition and "not a function" errors are
-- unchanged. Fixed arity, no varargs: LuaJIT traces it.
local MAX_CALLN = 8
local function unknown_call(name, argstr, n, tail)
  if n <= MAX_CALLN then
    if not tail then
      return nt_call("CALL" .. n, qstr(name) .. (n > 0 and (", " .. argstr) or ""), n + 1)
    end
    if n == 0 then return "CALL0(" .. qstr(name) .. ")" end
    return "CALL" .. n .. "(" .. qstr(name) .. ", " .. argstr .. ")"
  end
  if not tail then return nt_call("APP", symlit(name) .. ", " .. argstr, n + 1) end
  if n == 0 then return "APP(" .. symlit(name) .. ")" end
  return "APP(" .. symlit(name) .. ", " .. argstr .. ")"
end
C.MAX_CALLN = MAX_CALLN
-- APP with a fixed argument count (prims.lua), for a call through a value
local MAX_APPN = 4
C.MAX_APPN = MAX_APPN
local function app_name(n)
  if n >= 1 and n <= MAX_APPN then return "APP" .. n end
  return "APP"
end
-- A one-parameter lambda needs no MKFUN where APP can recover its arity from
-- debug.getinfo (is_raw_lambda in prims.lua); Lua 5.1 has no nparams.
local LAM1_RAW = debug and debug.getinfo and debug.getinfo(print, "u").nparams ~= nil
-- A compiled lambda called with fewer arguments than it takes sees nil in its last
-- parameter: nil is never a Shen value. It returns the partial application over what it
-- got (UPART, prims.lua) rather than run its body with nil. Compiled calls pass all the
-- arguments or go through APP; this is for a host calling it raw, and for thaw.
local function upart_guard(params, n)
  local last = params:match("([%w_]+)%s*$")
  local given = params:match("^(.*),%s*[%w_]+%s*$")
  return "if " .. last .. " == nil then local p = UPART(" .. n
    .. (given and (", " .. given) or "") .. "); return p end "
end
local function lam1(params, body)
  local fn = "function(" .. params .. ") " .. upart_guard(params, 1) .. body .. " end"
  if LAM1_RAW then return fn end
  return "MKFUN(1, " .. fn .. ")"
end

-- ------------------------------------------------------------------
-- atom / literal compilation
-- ------------------------------------------------------------------
local function catom(form, env)
  local t = type(form)
  if t == "number" then
    return string.format("%.17g", form):gsub("%.0$","")  -- numeric literal
  elseif t == "boolean" then
    return form and "true" or "false"
  elseif t == "string" then
    return qstr(form)
  elseif form == NIL then
    return "NIL"
  elseif is_symbol(form) then
    local lname = env[form.name]
    if lname then return lname end       -- bound variable
    return symlit(form.name)             -- self-evaluating symbol
  else
    error("catom: cannot compile " .. tostring(form))
  end
end

-- numeric literal needs care: keep integers exact
-- mtoint: PUC 5.3+ %d-format guard (string.format("%d", n) errors there for
-- an integral float outside int64 range). nil under LuaJIT/5.1.
--
-- TWO63: the %d path is only sound for integral values that fit in an int64.
-- LuaJIT/5.1 have no mtoint to fall back on, and there string.format("%d", n)
-- SATURATES instead of erroring -- 1e300 renders as 9223372036854775807, so
-- the literal was destroyed in the generated source, before evaluation:
-- (> 1e300 1e100) compiled to APP(S(">"), 9223372036854775807, ...) => false.
-- Range-check up front on every host; anything outside int64 falls through to
-- the round-tripping %.17g form that catom already uses for the same job.
-- Non-finite values (+-inf, NaN) fail the comparisons and take that same
-- fall-through path they took before -- unchanged, deliberately out of scope.
local mtoint = math.tointeger
local TWO63 = 9223372036854775808.0   -- 2^63, exact as a double
local function cnum(n)
  if n == math.floor(n) and n > -TWO63 and n < TWO63 then
    if mtoint then
      local i = mtoint(n)
      if i then return string.format("%d", i) end
      return string.format("%.17g", n)
    end
    return string.format("%d", n)
  end
  return string.format("%.17g", n)
end

-- ------------------------------------------------------------------
-- application
-- ------------------------------------------------------------------
local function ftab_ref(name)
  return 'F[' .. qstr(name) .. ']'
end

-- Direct `impl(...)` for self-calls and per-entry `local fN = F["name"]`
-- for other known-arity callees. Lookup happens once per invocation of
-- `impl`, not per inner call; redefinition between top-level calls is
-- still seen. Nested KC/IIFE bodies keep F["name"] (those locals are not
-- in scope). Self-calls use `impl` so recursion does not hash F at all.
local IN_IMPL = false
local DEFUN_NAME = nil
-- The body being compiled is a control form in value position, called and
-- returned from as a helper (see cexpr), so nothing in it is a tail call of the
-- enclosing function. VALUE_NEXT asks hoist_kc to mark the body it compiles.
local VALUE_BODY, VALUE_NEXT = false, false
local IN_FN_BODY = false
local FREF_LIST = {}
local FREF_MAP = {}
local function callee_ref(name)
  if not IN_IMPL then return ftab_ref(name) end
  if DEFUN_NAME and name == DEFUN_NAME then return "impl" end
  -- the fall-through clause of a define: looked up only if it runs
  if name == "shen.f-error" then return ftab_ref(name) end
  local ln = FREF_MAP[name]
  if ln then return ln end
  ln = "f" .. (#FREF_LIST + 1)
  FREF_LIST[#FREF_LIST + 1] = { name = name, ln = ln }
  FREF_MAP[name] = ln
  return ln
end

-- 2-arg numeric primitives that get inlined to an ENV fast-path helper
-- (see ENV.ADD/.../EQ in prims.lua and the call site in ccall). Track 1.1/1.2.
local ARITH2 = {
  ["+"]="ADD", ["-"]="SUB", ["*"]="MUL", ["/"]="DIV",
  [">"]="GT", ["<"]="LT", [">="]="GE", ["<="]="LE", ["="]="EQ",
}

-- Let-floating: rewrite (F a1...aN (let X V B)) -> (let X V (F a1...aN B)).
-- This collapses right-recursive let chains in continuation-passing code
-- (e.g. the Prolog backend generates many (let X (newpv A) (shen.gc A NEXT))
-- forms inside einsteins-riddle), which would otherwise compile to deeply
-- nested IIFEs that exceed Lua's chunk syntax-level limit.
--
-- This is sound when the let's value form V has no side effect that depends
-- on evaluating a1...aN first. We restrict to the LAST argument and require
-- preceding args to be atoms/unbound symbols (pure variable / literal refs)
-- so the visible evaluation order is preserved.
local function arg_pure(form, env)
  if not is_cons(form) then return true end
  return false
end
-- Recognised special forms that must NOT be treated as ordinary calls when
-- recursing for deep let-floating.
local SPECIAL_HEADS = {
  ["if"]=true, ["cond"]=true, ["let"]=true, ["do"]=true,
  ["trap-error"]=true, ["and"]=true, ["or"]=true,
  ["lambda"]=true, ["freeze"]=true, ["defun"]=true, ["type"]=true,
}
local function try_let_float(form, env)
  -- Never treat a binder / control form as if it were an ordinary call.
  -- In particular (lambda V BODY) and (freeze BODY) must NOT have their body
  -- floated out, because that would move the body's enclosed lets to an outer
  -- scope where the binder's variable (V) is no longer in scope when the body
  -- references it. (Concrete bug: defprolog `mapit` source has
  -- `(lambda Z112 (lambda Z113 (let W114 ... (let W115 (lambda ... Z113 ...) ...))))`
  -- where the inner lambda body's freeze references Z113. Floating the let
  -- out of `(lambda Z113 ...)` strands that Z113 reference outside its binder
  -- and the compiler emits `S("Z113")` (a self-evaluating symbol) instead of
  -- the captured Lua local -- causing mapit to silently produce false.)
  local head = car(form)
  if is_symbol(head) and not env[head.name] and SPECIAL_HEADS[head.name] then
    return nil
  end
  local args_node = cdr(form)
  if args_node == NIL then return nil end
  -- find the last cons cell of the arg list
  local prev_chain = {}
  local cur = args_node
  while cdr(cur) ~= NIL do
    prev_chain[#prev_chain+1] = car(cur)
    cur = cdr(cur)
  end
  local last = car(cur)
  -- preceding args must be pure (atoms / unbound symbols) so floating preserves
  -- the visible evaluation order.
  for i=1,#prev_chain do
    if not arg_pure(prev_chain[i], env) then return nil end
  end
  local x, val, new_last
  if is_cons(last) and is_symbol(car(last)) and car(last).name == "let"
     and not env["let"] then
    x   = car(cdr(last))
    val = car(cdr(cdr(last)))
    new_last = car(cdr(cdr(cdr(last))))
  elseif is_cons(last) and is_symbol(car(last))
         and not env[car(last).name]
         and not SPECIAL_HEADS[car(last).name] then
    -- Recurse: try to float a let out of the last arg's own last-arg chain.
    -- This collapses (F1 _ (F2 _ (let X V B))) into (let X V (F1 _ (F2 _ B))).
    local inner = try_let_float(last, env)
    if not (inner and is_cons(inner) and is_symbol(car(inner))
            and car(inner).name == "let") then
      return nil
    end
    x   = car(cdr(inner))
    val = car(cdr(cdr(inner)))
    new_last = car(cdr(cdr(cdr(inner))))
  else
    return nil
  end
  -- rebuild (F prev... new_last)
  local new_args = cons(new_last, NIL)
  for i=#prev_chain,1,-1 do new_args = cons(prev_chain[i], new_args) end
  local new_call = cons(car(form), new_args)
  return cons(R.intern("let"), cons(x, cons(val, cons(new_call, NIL))))
end

-- ------------------------------------------------------------------
-- hd/tl accessor-chain hoisting (pattern-match support).
--
-- The KL that Shen's pattern compiler emits for a rule over a nested literal
-- structure re-derives the full accessor path at EVERY test and in every
-- result position: (= 97 (hd (hd (hd (hd (tl X)))))), then the same spine one
-- step deeper for the next test, and so on. Compiled naively that is O(n^2)
-- generated code, and a single deep chain alone can exceed LuaJIT's parser
-- nesting budget ("chunk has too many syntax levels"). So at STATEMENT points
-- inside ctail (if/and/or tests, let values, `return <call>`) we bind each
-- hd/tl step to a Lua local ONCE and let later chains extend from the cached
-- prefix: `local p1 = F["tl"](a1); local p2 = F["hd"](p1); ...`.
--
-- Safety rules (all enforced below):
--   * Only chains of non-shadowed `hd`/`tl` applications rooted (transitively)
--     at an env-bound variable participate. Each step still calls through
--     F["hd"]/F["tl"], exactly as the inline form did.
--   * Hoisting happens only while HOIST.pure holds: everything the statement
--     expression evaluates BEFORE the chain is effect-free (atoms, other
--     hoisted chains, cons construction, cons?/=/not). The first subexpression
--     that could observably error or side-effect clears the flag, and later
--     chains stay inline -- so visible evaluation order never changes.
--     Hoisted chains are emitted in compile order = left-to-right evaluation
--     order, so order AMONG chains is preserved too.
--   * HOIST is nil (and the cache reset) inside anything compiled as a
--     separate or deferred Lua function -- lambda/freeze bodies, KC bodies,
--     trap-error closures, do-IIFEs -- so a chain is never evaluated earlier
--     (or less conditionally) than its source position.
--   * CCACHE is block-scoped: a branch nested inside `if ... then ... end`
--     caches into a child scope that is discarded on exit, so a cached local
--     is only ever referenced from code it dominates.
--   * Caching does change the NUMBER of F["hd"]/F["tl"] calls executed (each
--     step runs once per match attempt instead of once per test). hd/tl are
--     pure structural reads of immutable cons cells, so results -- including
--     failure behavior -- are identical; this is the same class of tradeoff
--     as the ARITH2/cons inline fast paths above.
--   * Locals are the scarce resource (200/function). After CSE_MAX_LOCALS
--     hoisted locals in one function we spill further steps into a scratch
--     table PT (cf. try_flatten_call_chain), declared at function top only
--     when actually used; contexts that cannot declare PT simply stop
--     hoisting and keep today's inline chains.
-- ------------------------------------------------------------------
local CSE_MAX_LOCALS = 100
local CCACHE = {}   -- chain key -> Lua local/slot name, block-scoped via __index
local HOIST = nil   -- nil, or { out = {stmt strings}, pure = bool } at a flush site
-- nloc: every Lua local this function has declared so far (params, let
-- locals, hoisted chain steps, fN callee refs), summed across branches, so it
-- over-approximates the live count Lua checks against its 200 cap.
local FNL = { np = 0, npt = 0, pt = false, can_pt = false, nloc = 0 }  -- per-Lua-function

local WIDE = false  -- wide mode (see capture_plan)
local WIDE_ARGS = 100

local function new_fnl(can_pt, nparams)
  return { np = 0, npt = 0, pt = false, can_pt = can_pt, nloc = nparams or 0 }
end

local function child_cache()
  return setmetatable({}, { __index = CCACHE })
end

-- Canonical key for a pure accessor chain, or nil if `form` is not one.
-- Returns key, depth. Depth 0 = bare bound variable.
local function chain_key(form, env)
  if is_symbol(form) then
    local ln = env[form.name]
    if ln then return ln, 0 end
    return nil
  end
  if not is_cons(form) then return nil end
  local h = form[1]
  if not (is_symbol(h) and (h.name == "hd" or h.name == "tl") and not env[h.name]) then
    return nil
  end
  local rest = form[2]
  if not (is_cons(rest) and rest[2] == NIL) then return nil end
  local k, d = chain_key(rest[1], env)
  if not k then return nil end
  return (h.name == "hd" and "h" or "t") .. k, d + 1
end

-- Proven conses. A test (cons? E), E a chain rooted at a bound variable, proves
-- E is a cons in the code the test dominates, so hd/tl of E there need no check
-- of their own: E[1] / E[2] instead of an HD/TL call. Pattern-match bodies are
-- mostly this shape. It saves an interpreted call per access, and on a trace it
-- keeps recording from stopping at the HD or is_cons root trace, which made
-- TRMC builders' traces come out differently from run to run (nrev: 185 billion
-- or 287 billion instructions). Variables never change in a dominated region: a
-- Lua name is bound once, and the one reassignment, of a self-tail loop's
-- params, is followed by `goto tco` and the test runs again. Conses are
-- immutable as to being conses, and HD/TL ignore a redefined hd/tl on a cons
-- already, so nothing observable changes. Keys are chain_key's.
local PROVEN = {}
-- Same keys, a different table: a chain proved a number. Cons and number are
-- not the same fact. Division is never raw: Lua `/` of zero is inf, and KL
-- raises. Comparisons and + - * become Lua operators only when both sides are
-- numbers, which does not coerce strings.
local PROVEN_NUM = {}
local NUM_BIN = { ["+"] = true, ["-"] = true, ["*"] = true }
local function add_cons_facts(test, env, into)
  if not is_cons(test) then return end
  local h = test[1]
  if not (is_symbol(h) and not env[h.name]) then return end
  local rest = test[2]
  if not (is_cons(rest)) then return end
  if h.name == "type" and rest[2] and is_cons(rest[2]) and rest[2][2] == NIL
     and C.ARITY["type"] == 2 then
    add_cons_facts(rest[1], env, into)
  elseif h.name == "cons?" and rest[2] == NIL and C.ARITY["cons?"] == 1 then
    local k = chain_key(rest[1], env)
    if k then into[k] = true end
  elseif h.name == "and" and is_cons(rest[2]) and rest[2][2] == NIL then
    add_cons_facts(rest[1], env, into)
    add_cons_facts(rest[2][1], env, into)
  end
end
local function add_num_facts(test, env, into)
  if not is_cons(test) then return end
  local h = test[1]
  if not (is_symbol(h) and not env[h.name]) then return end
  local rest = test[2]
  if not is_cons(rest) then return end
  if h.name == "type" and rest[2] and is_cons(rest[2]) and rest[2][2] == NIL
     and C.ARITY["type"] == 2 then
    add_num_facts(rest[1], env, into)
  elseif h.name == "number?" and rest[2] == NIL and C.ARITY["number?"] == 1 then
    local k = chain_key(rest[1], env)
    if k then into[k] = true end
  elseif h.name == "=" and is_cons(rest[2]) and rest[2][2] == NIL
     and C.ARITY["="] == 2 then
    local function side(num, other)
      if type(num) ~= "number" then return end
      local k = chain_key(other, env)
      if k then into[k] = true end
    end
    side(rest[1], rest[2][1])
    side(rest[2][1], rest[1])
  elseif h.name == "and" and is_cons(rest[2]) and rest[2][2] == NIL then
    add_num_facts(rest[1], env, into)
    add_num_facts(rest[2][1], env, into)
  end
end
-- f(...) with test's facts added. A flat table with an undo list: a
-- then-spine nests one scope per pattern test, past Lua's 100 __index links.
local function with_facts(test, env, f, ...)
  local cfacts, nfacts = {}, {}
  add_cons_facts(test, env, cfacts)
  add_num_facts(test, env, nfacts)
  local added_c, added_n = {}, {}
  for k in pairs(cfacts) do
    if not PROVEN[k] then PROVEN[k] = true; added_c[#added_c + 1] = k end
  end
  for k in pairs(nfacts) do
    if not PROVEN_NUM[k] then PROVEN_NUM[k] = true; added_n[#added_n + 1] = k end
  end
  local r = f(...)
  for i = 1, #added_c do PROVEN[added_c[i]] = nil end
  for i = 1, #added_n do PROVEN_NUM[added_n[i]] = nil end
  return r
end
function C.proven_count()
  local n = 0
  for _ in pairs(PROVEN) do n = n + 1 end
  return n
end
local function proven_cons(form, env)
  local k = chain_key(form, env)
  return k ~= nil and PROVEN[k] == true
end
local function known_num(form, env)
  if type(form) == "number" then return true end
  local k = chain_key(form, env)
  if k and PROVEN_NUM[k] then return true end
  if not is_cons(form) then return false end
  local h = form[1]
  if not (is_symbol(h) and NUM_BIN[h.name] and not env[h.name]
          and C.ARITY[h.name] == 2) then
    return false
  end
  local a = form[2]
  if not (is_cons(a) and is_cons(a[2]) and a[2][2] == NIL) then return false end
  return known_num(a[1], env) and known_num(a[2][1], env)
end
-- A value that is a cons: a (cons A B) form, or a chain already proved one.
-- (hd X) is not a cons just because X is.
local function known_cons_val(form, env)
  if proven_cons(form, env) then return true end
  if not is_cons(form) then return false end
  local h = form[1]
  if not (is_symbol(h) and h.name == "cons" and not env["cons"]
          and C.ARITY["cons"] == 2) then
    return false
  end
  local a = form[2]
  return is_cons(a) and is_cons(a[2]) and a[2][2] == NIL
end
-- The new local `ln` inherits a fact from the value it is bound to. Read the
-- value's fact in `env` (before the name is rebound): (let X X ...) keeps X's
-- fact. Undo after the body is compiled.
local function push_value_facts(val, ln, env)
  local added_c, added_n = {}, {}
  if known_cons_val(val, env) and not PROVEN[ln] then
    PROVEN[ln] = true; added_c[#added_c + 1] = ln
  end
  if known_num(val, env) and not PROVEN_NUM[ln] then
    PROVEN_NUM[ln] = true; added_n[#added_n + 1] = ln
  end
  return function()
    for i = 1, #added_c do PROVEN[added_c[i]] = nil end
    for i = 1, #added_n do PROVEN_NUM[added_n[i]] = nil end
  end
end
-- field i of a cons-valued Lua expression
local function cell_field(expr, i)
  if expr:match("^[%a_][%w_]*$") then return expr .. "[" .. i .. "]" end
  return "(" .. expr .. ")[" .. i .. "]"
end

-- Bind one computed step to a fresh local (or PT slot past the local budget).
-- Returns the reference string, or nil if no slot is available.
local function chain_slot(expr)
  if FNL.np < CSE_MAX_LOCALS then
    FNL.np = FNL.np + 1
    FNL.nloc = FNL.nloc + 1
    local ln = gen("p")
    HOIST.out[#HOIST.out+1] = "local " .. ln .. " = " .. expr .. "; "
    return ln
  end
  if not FNL.can_pt then return nil end
  FNL.pt = true
  FNL.npt = FNL.npt + 1
  local slot = "PT[" .. FNL.npt .. "]"
  HOIST.out[#HOIST.out+1] = slot .. " = " .. expr .. "; "
  return slot
end

local function chain_materialize(form, env)
  if is_symbol(form) then return env[form.name] end
  local key = chain_key(form, env)
  local hit = CCACHE[key]
  if hit then return hit end
  local inner = chain_materialize(form[2][1], env)
  -- HD/TL helpers (see ccall): same is_cons check as F["hd"]/F["tl"], but a
  -- direct ENV lookup rather than an F-table hash at every pattern step.
  local expr
  if proven_cons(form[2][1], env) then
    expr = cell_field(inner, form[1].name == "hd" and 1 or 2)
  else
    expr = (form[1].name == "hd" and "HD(" or "TL(") .. inner .. ")"
  end
  local name = chain_slot(expr)
  if not name then return expr end   -- slot budget exhausted: stay inline
  CCACHE[key] = name
  return name
end

local function try_chain(form, env)
  if not (HOIST and HOIST.pure) then return nil end
  -- exact-arity F["hd"]/F["tl"] emission below must match what ccall would
  -- have emitted; bail if someone redefined them with a different arity
  if C.ARITY["hd"] ~= 1 or C.ARITY["tl"] ~= 1 then return nil end
  local key, depth = chain_key(form, env)
  if not key or depth == 0 then return nil end
  local hit = CCACHE[key]
  if hit then return hit end
  if depth < 2 then return nil end   -- single step: not worth a local
  return chain_materialize(form, env)
end

-- Heads whose exact-arity application can neither side-effect nor raise, so
-- evaluating a later hoisted chain ahead of them is unobservable. Everything
-- else (user calls, arithmetic that can type-error, control-form KC calls,
-- APP dispatch, un-hoisted hd/tl) clears HOIST.pure.
local PURE_HEADS = {
  ["cons?"]=true, ["="]=true, ["cons"]=true, ["not"]=true,
  ["empty?"]=true, ["number?"]=true, ["string?"]=true, ["boolean?"]=true,
}

-- Compile `form` as the value expression of a statement being emitted NOW,
-- with chain hoisting enabled. Returns prefix statements and the expression.
local function cstmt_expr(form, env)
  local saved = HOIST
  HOIST = { out = {}, pure = true }
  local e = cexpr(form, env)
  local pre = table.concat(HOIST.out)
  HOIST = saved
  return pre, e
end

-- Flatten a deep right-spine call chain (F1 ... (F2 ... (F3 ... INNER)))
-- into a sequence of local assignments. Without this, the chained
-- shen.gc(A, shen.gc(A, shen.gc(A, ...))) calls produced by the Shen Prolog
-- compiler hit Lua's expression-complexity limit (~200 nested calls).
-- Only valid in statement (tail) position because we emit `local` bindings.
local function try_flatten_call_chain(form, env)
  -- Chain-CSE handles pure hd/tl accessor spines (see block above): it
  -- budgets locals and spills to PT, whereas a frame here costs one `local c`
  -- unconditionally -- a ~300-step pattern path would blow the 200-local
  -- limit. So never treat a pure chain as frames: stop the walk there and
  -- let it compile as this chain's (or the enclosing call's) value.
  local chain_ok = C.ARITY["hd"] == 1 and C.ARITY["tl"] == 1
  -- Walk into the last-arg chain, building a list of call frames.
  local frames = {}   -- each: { head_form, prev_args_array }
  local cur = form
  while is_cons(cur) and is_symbol(car(cur)) and not env[car(cur).name]
        and not SPECIAL_HEADS[car(cur).name]
        and not (chain_ok and chain_key(cur, env)) do
    local args_node = cdr(cur)
    if args_node == NIL then break end
    local prev = {}
    local c = args_node
    while cdr(c) ~= NIL do prev[#prev+1] = car(c); c = cdr(c) end
    frames[#frames+1] = { car(cur), prev }
    cur = car(c)
  end
  if #frames < 16 then return nil end   -- not deep enough to flatten
  local stmts = {}

  -- EVALUATION ORDER. Shen evaluates operands left to right -- shen-go,
  -- shen-cl and shen-rust all do -- but this lowering builds the chain from
  -- the INSIDE OUT, so anything emitted at a call site runs after everything
  -- emitted for the frames nested inside it. Left-to-right therefore means:
  -- every non-last argument of every frame must be evaluated HERE, outermost
  -- frame first, before the innermost value; the call sites below then only
  -- reference the results.
  --
  -- Only arguments that can actually be observed need that treatment.
  -- `arg_pure` args are atoms / unbound symbols / already-bound Lua locals:
  -- no effects, and nothing in a straight-line chain can change them, so they
  -- stay INLINE at the call site. That matters -- the chains this lowering
  -- exists for (the Prolog compiler's shen.gc(A, shen.gc(A, ...)) CPS spines)
  -- have nothing but variable refs in those positions, so they keep exactly
  -- the code they had before.
  --
  -- The hoisted values go into one scratch TABLE rather than into `local`s.
  -- Locals are the scarce resource here: Lua allows 200 per function and the
  -- chain already spends one per frame, so hoisting into locals would halve
  -- the depth this lowering can handle. The table is emitted only when some
  -- argument actually needs it.
  local nhoist = 0
  for i=1,#frames do
    local prevs = frames[i][2]
    for j=1,#prevs do
      if not arg_pure(prevs[j], env) then nhoist = nhoist + 1 end
    end
  end
  local pre = {}   -- pre[i][j] = Lua expression string for frame i's arg j
  if nhoist > 0 then
    local tname = gen("t")
    stmts[#stmts+1] = "local " .. tname .. " = {};"
    local k = 0
    for i=1,#frames do
      local prevs = frames[i][2]
      local strs = {}
      for j=1,#prevs do
        if arg_pure(prevs[j], env) then
          strs[j] = cexpr(prevs[j], env)
        else
          k = k + 1
          local slot = tname .. "[" .. k .. "]"
          stmts[#stmts+1] = slot .. " = " .. cexpr(prevs[j], env) .. ";"
          strs[j] = slot
        end
      end
      pre[i] = strs
    end
  else
    for i=1,#frames do
      local prevs = frames[i][2]
      local strs = {}
      for j=1,#prevs do strs[j] = cexpr(prevs[j], env) end
      pre[i] = strs
    end
  end

  -- innermost value next
  -- If the innermost form is a (do A1 A2 ... AN), emit A1..A_{N-1} as
  -- statement-level side-effects (block-scoped `do local _ = A end`, no
  -- closure) and use AN as the value expression. This avoids wrapping the
  -- whole innermost in a single IIFE that would capture every flattened
  -- local as an upvalue (Lua caps at 60 upvalues per function).
  local val_form = cur
  if is_cons(cur) and is_symbol(cur[1]) and not env["do"]
     and cur[1].name == "do" then
    local do_args = to_array(cdr(cur))
    for i=1,#do_args-1 do
      stmts[#stmts+1] = "do local _ = " .. cexpr(do_args[i], env) .. " end"
    end
    val_form = do_args[#do_args]
  end
  -- The innermost value is compiled at a statement position of its own, so
  -- give it a chain-hoist flush site: a pure hd/tl spine terminating the
  -- frame chain (where the walk above stopped) then binds its steps to
  -- budgeted locals instead of one giant nested expression. Runtime order is
  -- unchanged: these prefix statements run after the hoisted frame args
  -- above, exactly where the inner value was evaluated before.
  local inner_name = gen("c")
  local saved_h = HOIST
  HOIST = { out = {}, pure = true }
  local innerc = cexpr(val_form, env)
  for i = 1, #HOIST.out do stmts[#stmts+1] = HOIST.out[i] end
  HOIST = saved_h
  stmts[#stmts+1] = "local " .. inner_name .. " = " .. innerc .. ";"
  -- build each call up to but not including the outermost
  for i=#frames, 2, -1 do
    local frame = frames[i]
    local hname = frame[1].name
    local prev_strs = pre[i]
    local arg_list
    if #prev_strs == 0 then arg_list = inner_name
    else arg_list = table.concat(prev_strs, ", ") .. ", " .. inner_name end
    local next_name = gen("c")
    -- use ccall semantics via a single-shot synthetic form
    local synth = cons(frame[1], NIL)
    -- prepend prev args + inner placeholder. Build a synthetic AST node so
    -- we can reuse ccall for arity-correct dispatch.
    -- We don't actually need the AST; emit a direct F[...] call using ARITY.
    local ar = C.ARITY[hname]
    local call_str
    -- not the outermost frame: a non-tail call (counted, see nt_call)
    if ar and #prev_strs + 1 == ar then
      call_str = LEAF[hname] and (callee_ref(hname) .. "(" .. arg_list .. ")")
                 or nt_call(callee_ref(hname), arg_list, ar)
    else
      -- fall back to APP for mismatched arity; late-bound for unknown
      call_str = ar and nt_call("APP", symlit(hname) .. ", " .. arg_list, #prev_strs + 2)
                 or unknown_call(hname, arg_list, #prev_strs + 1)
    end
    if WIDE then
      -- one local for the whole chain: each step reads only the previous one
      stmts[#stmts+1] = inner_name .. " = " .. call_str .. ";"
    else
      stmts[#stmts+1] = "local " .. next_name .. " = " .. call_str .. ";"
      inner_name = next_name
    end
  end
  -- outermost: emit as return statement
  local frame = frames[1]
  local hname = frame[1].name
  local prev_strs = pre[1]
  local arg_list
  if #prev_strs == 0 then arg_list = inner_name
  else arg_list = table.concat(prev_strs, ", ") .. ", " .. inner_name end
  local ar = C.ARITY[hname]
  local call_str
  if ar and #prev_strs + 1 == ar then
    call_str = callee_ref(hname) .. "(" .. arg_list .. ")"
  else
    call_str = ar and ("APP(" .. symlit(hname) .. ", " .. arg_list .. ")")
               or unknown_call(hname, arg_list, #prev_strs + 1, true)
  end
  TCOUNT = TCOUNT + 1
  stmts[#stmts+1] = ret(call_str)
  return table.concat(stmts, " ")
end


-- Curried call chains ((((fn f) a1) a2) ... an). Shen 42 translates a call
-- as this chain whenever f's arity is unknown at TRANSLATION time -- which
-- is every call into a library that the same file `load`s, even inside
-- `define`s, because the kernel reads the whole outer file before the
-- nested load has run. Compiled literally that is n nested APPs and n-1
-- partial-application closures per call (~2.5 us for a 4-argument call).
--
-- Emitted instead:  CURn(fn(S"f"), a1, ..., an). Lua evaluates the
-- arguments left to right, so (fn f) still runs -- and still raises for an
-- undefined f -- before a1. When the function's runtime arity is n, every
-- intermediate application of the original was a side-effect-free partial,
-- so the direct call g(a1..an) is exactly equivalent. Otherwise CURn
-- replays the original nested APPs on the already-evaluated arguments;
-- that fallback can only reorder effects if an intermediate application
-- runs code AND a later argument has effects. So the rewrite applies only
-- when a2..an are atoms or local variables, whose evaluation order is
-- unobservable. Even a known compile-time arity can change after a
-- redefinition: evaluating effectful operands eagerly would break the
-- fallback's ordering and error short-circuiting. Every level must apply
-- exactly one argument (the kernel's curried form); a multi-argument level
-- ((fn f) a b) is left to APP, whose dispatch differs from nesting for a
-- function with no recorded arity.
local function order_free(form, env)
  if is_cons(form) then return false end
  return true   -- number/string/boolean/(), symbol literal or local variable
end

local function curried_call(form, env, tail, last)
  local args = {}
  local cur = form
  while is_cons(cur) and is_cons(car(cur)) do
    local rest = cdr(cur)
    if not (is_cons(rest) and cdr(rest) == NIL) then return nil end
    table.insert(args, 1, car(rest))
    cur = car(cur)
  end
  if not is_cons(cur) then return nil end
  local chead, rest = car(cur), cdr(cur)
  if not (is_symbol(chead) and is_cons(rest) and cdr(rest) == NIL) then return nil end
  local gref
  if chead.name == "fn" and not env["fn"] then
    -- (fn SYM): SYM a symbol literal
    local sym = car(rest)
    if not (is_symbol(sym) and not env[sym.name]) then return nil end
    if #args < 1 or #args > MAX_CALLN then return nil end
    for i = 2, #args do
      if not order_free(args[i], env) then return nil end
    end
    gref = callee_ref("fn") .. "(" .. symlit(sym.name) .. ")"
  elseif env[chead.name] then
    -- a call through a local variable, ((((G a1) a2) ... an)): Shen's
    -- (G a1 ... an) for a G it knows nothing about. G and a1 go first in
    -- both forms, whatever a1 is.
    table.insert(args, 1, car(rest))
    if #args < 2 or #args > MAX_CALLN then return nil end
    gref = env[chead.name]
    local n = #args
    local free = true
    for i = 2, n do free = free and order_free(args[i], env) end
    if not free then
      -- only the last argument may do anything: the earlier ones are read
      -- twice, and PRE needs them before it runs
      for i = 1, n - 1 do
        if not order_free(args[i], env) then return nil end
      end
      local cs = {}
      for i = 1, n - 1 do cs[i] = cexpr(args[i], env) end
      local head = gref .. ", " .. table.concat(cs, ", ")
      local a = head .. ", PRE" .. n .. "(" .. head .. "), " .. (last or cexpr(args[n], env))
      if not tail then return nt_call("CUR" .. n .. "P", a, n + 2) end
      return "CUR" .. n .. "P(" .. a .. ")"
    end
  else
    return nil
  end
  local n = #args
  local cargs = {}
  for i = 1, n - 1 do cargs[i] = cexpr(args[i], env) end
  cargs[n] = last or cexpr(args[n], env)
  if not tail then
    return nt_call("CUR" .. n, gref .. ", " .. table.concat(cargs, ", "), n + 1)
  end
  return "CUR" .. n .. "(" .. gref .. ", " .. table.concat(cargs, ", ") .. ")"
end

-- The form whose call cexpr_tail is compiling: the body of a lambda or
-- freeze, whose call is a Lua tail call and so is not counted (nt_call).
local TAIL_FORM = nil
local function cexpr_tail(form, env)
  local saved = TAIL_FORM
  TAIL_FORM = form
  local s = cexpr(form, env)
  TAIL_FORM = saved
  return s
end

-- what a test can skip its boolean check for (see bc)
local BOOLEAN_FORMS = {}
for _, n in ipairs({
  "not", "cons?", "empty?", "number?", "string?", "symbol?", "boolean?", "absvector?",
  "integer?", "variable?", "tuple?", "vector?", "shen.+string?", "shen.+vector?",
  "shen.pvar?", "shen.ccons?", "shen.unlocked?", "shen.bc",
}) do BOOLEAN_FORMS[n] = 1 end
for _, n in ipairs({ "=", "==", "<", ">", "<=", ">=", "and", "or", "element?", "shen.hds=?" }) do
  BOOLEAN_FORMS[n] = 2
end
-- only a saturated call: a predicate with too few arguments is a closure
local function gives_boolean(form, env)
  if form == true or form == false then return true end
  if not is_cons(form) then return false end
  local h = car(form)
  if not (is_symbol(h) and not env[h.name]) then return false end
  local want = BOOLEAN_FORMS[h.name]
  return want ~= nil and #to_array(cdr(form)) == want
end

-- cexpr_tail for the whole body of a lambda or a freeze: whatever enclosed it, its
-- tail is a tail call of a function of its own (see leave_as_tail_call)
local function fn_body_tail(form, env)
  local saved_fn, saved_value = IN_FN_BODY, VALUE_BODY
  IN_FN_BODY, VALUE_BODY = true, false
  local s = cexpr_tail(form, env)
  IN_FN_BODY, VALUE_BODY = saved_fn, saved_value
  return s
end

-- compile a call (F a1..an) in expression position; `tail`: it is the
-- value of a Lua `return` (ctail), so it is not counted (nt_call)
local function ccall(form, env, tail)
  -- a counting defun's own tail call: arguments that make counted calls are
  -- hoisted into TAILPRE, to run before the count is restored (ret)
  local hoist = tail and CNT and CNT.ret
  tail = tail or form == TAIL_FORM
  if tail and not (is_symbol(car(form)) and not env[car(form).name]
                   and LEAF[car(form).name]) then
    TCOUNT = TCOUNT + 1
  end
  local n0 = NTCOUNT
  local head = car(form)
  local args = to_array(cdr(form))
  local cargs = {}
  for i=1,#args do cargs[i] = cexpr(args[i], env) end
  local function hoist_args(hv)
    local vs = {}
    if hv then vs[1] = hv end
    for i = 1, #cargs do vs[#vs + 1] = cargs[i] end
    local ts = {}
    if #vs > 40 then
      -- one local, not one per argument (Lua's 200-locals cap)
      local t = gen("t")
      for i = 1, #vs do ts[i] = t .. "[" .. i .. "]" end
      TAILPRE = "local " .. t .. " = {" .. table.concat(vs, ", ") .. "}; "
    else
      for i = 1, #vs do ts[i] = gen("t") end
      TAILPRE = "local " .. table.concat(ts, ", ") .. " = " .. table.concat(vs, ", ") .. "; "
    end
    local k = hv and 1 or 0
    for i = 1, #cargs do cargs[i] = ts[i + k] end
    return hv and ts[1]
  end
  if hoist and NTCOUNT ~= n0 and is_symbol(head) and not env[head.name] then
    hoist_args(nil)
  end
  local argstr = table.concat(cargs, ", ")
  if WIDE and #cargs > WIDE_ARGS then
    -- each argument would hold a register until the call
    argstr = "UNPACK({" .. argstr .. "}, 1, " .. #cargs .. ")"
  end
  -- Chain-hoist purity: this application runs after its args; anything the
  -- statement evaluates after it may no longer be hoisted ahead of it unless
  -- the head is known effect-free and non-raising.
  if HOIST and HOIST.pure then
    if not (is_symbol(head) and not env[head.name] and PURE_HEADS[head.name]) then
      HOIST.pure = false
    end
  end

  if is_symbol(head) and not env[head.name] then
    local name = head.name
    local ar = C.ARITY[name]
    if ar ~= nil then
      if #args == ar then
        -- Explicitly registered port primitives are emitted as direct calls to
        -- an ENV helper. The helper is captured by cdefun's chunk-local import
        -- above, avoiding both the F-table hash and a generic apply trampoline.
        -- This path is opt-in so ordinary Shen functions still observe late
        -- redefinition and FASL replay exactly as before.
        local direct = C.DIRECT[name]
        if direct and direct.arity == ar then
          return direct.env .. "(" .. argstr .. ")"
        end
        -- Track 1.1/1.2: inline 2-arg numeric prims to ENV fast-paths (ADD,
        -- SUB, ..., EQ) instead of an F-table hash lookup. The helpers guard on
        -- type(number) and fall back to F[name], preserving KL semantics + late
        -- binding. Only when the head isn't a locally-bound var (checked above).
        -- Equality specialization (shen-scheme emit-equality-check). When one
        -- operand is a compile-time atom — (), a boolean/number/string
        -- literal, or an unbound (self-evaluating) symbol — KL `=` is Lua
        -- identity/`==` (interned symbols, interned strings, unique NIL).
        -- Avoids the EQ helper entirely at the pattern-match sites the kernel
        -- emits as `(= () X)` / `(= true X)` / `(= foo X)`.
        if name == "=" and ar == 2 then
          local function atom_lit(form)
            if form == NIL then return true end
            local t = type(form)
            if t == "number" or t == "boolean" or t == "string" then return true end
            return is_symbol(form) and not env[form.name]
          end
          if atom_lit(args[1]) or atom_lit(args[2]) then
            return "(" .. cargs[1] .. ")==(" .. cargs[2] .. ")"
          end
        end
        local helper = ARITH2[name]
        if helper and ar == 2 then
          -- Raw + - * and the four comparisons once both sides are numbers.
          -- `/` stays DIV: raw Lua division by zero does not raise.
          local raw = ({ ["+"]="+", ["-"]="-", ["*"]="*",
                          [">"]=">", ["<"]="<", [">="]=">=", ["<="]="<=" })[name]
          if raw and known_num(args[1], env) and known_num(args[2], env) then
            return "(" .. cargs[1] .. ")" .. raw .. "(" .. cargs[2] .. ")"
          end
          return helper .. "(" .. argstr .. ")"
        end
        -- Inline exact-arity (cons A B) as a bare table+metatable construction
        -- (ENV.CMT is the runtime Cons metatable). Rationale: cons is the
        -- single hottest call in list-heavy workloads (urdr's software
        -- SHA-256: bits are cons lists), and routing it through the F["cons"]
        -- wrapper proto makes that tiny function a JIT trace hotspot in its
        -- own right — on LuaJIT it ends up blacklisted (repeated aborts of
        -- traces rooted in it), after which EVERY caller's trace that reaches
        -- it aborts too ("blacklisted at prims.lua"), demoting whole suites to
        -- the interpreter. Emitted inline there is no proto to blacklist, and
        -- hot traces can sink the allocation. Same late-binding tradeoff as
        -- the ARITH2 fast paths above: a runtime redefinition of `cons` is
        -- not seen by already-compiled exact-arity call sites.
        if name == "cons" and ar == 2 then
          return "setmetatable({" .. argstr .. "}, CMT)"
        end
        -- Unary KLambda ops that map onto a Lua test / operator (shen-scheme
        -- unary-op-mapping). `not` matches the kernel `(if V false true)` —
        -- Lua truthiness, no boolean guard. `hd`/`tl`/`thaw` go through ENV
        -- helpers that keep the primitive's error / thunk paths.
        if name == "empty?" and ar == 1 then
          return "(" .. argstr .. ")==NIL"
        end
        if name == "cons?" and ar == 1 then
          return "getmetatable(" .. argstr .. ")==CMT"
        end
        if name == "number?" and ar == 1 then
          return "type(" .. argstr .. ")==\"number\""
        end
        if name == "string?" and ar == 1 then
          return "type(" .. argstr .. ")==\"string\""
        end
        if name == "boolean?" and ar == 1 then
          return "type(" .. argstr .. ")==\"boolean\""
        end
        if name == "not" and ar == 1 then
          if gives_boolean(args[1], env) then return "not (" .. argstr .. ")" end
          return "not BC(" .. argstr .. ")"
        end
        if name == "shen.bc" and ar == 1 then return "BC(" .. argstr .. ")" end
        if name == "hd" and ar == 1 then
          if proven_cons(args[1], env) then return cell_field(argstr, 1) end
          return "HD(" .. argstr .. ")"
        end
        if name == "tl" and ar == 1 then
          if proven_cons(args[1], env) then return cell_field(argstr, 2) end
          return "TL(" .. argstr .. ")"
        end
        if name == "thaw" and ar == 1 then
          if not tail then return nt_call("THAW", argstr, 1) end
          return "THAW(" .. argstr .. ")"
        end
        -- `(intern "foo")` is a compile-time intern (shen-scheme: quote).
        -- "true"/"false" follow the intern primitive's boolean mapping.
        if name == "intern" and ar == 1 and type(args[1]) == "string" then
          local s = args[1]
          if s == "true" then return "true" end
          if s == "false" then return "false" end
          return symlit(s)
        end
        -- (value LIT): direct GLOBALS access (shen-scheme static globals).
        -- Unbound still errors via the primitive fallback. `set` is NOT
        -- inlined: boot.lua's fasl recorder wraps F["set"] to capture
        -- expansion-time globals, and a SET_S that wrote GLOBALS directly
        -- would silently drop those records (stdlib image ≠ uncached boot).
        if name == "value" and ar == 1 and is_symbol(args[1]) and not env[args[1].name] then
          return "VALUE_S(" .. qstr(args[1].name) .. ")"
        end
        -- String / vector primitives that map onto Lua ops (fallback helpers
        -- preserve KL error messages on the slow path).
        if name == "cn" and ar == 2 then return "CN(" .. argstr .. ")" end
        if name == "@s" and ar == 2 then return "CN(" .. argstr .. ")" end
        if name == "pos" and ar == 2 then return "POS(" .. argstr .. ")" end
        if name == "tlstr" and ar == 1 then return "TLSTR(" .. argstr .. ")" end
        if name == "string->n" and ar == 1 then
          -- (string->n (pos S I)) / (string->n (hdstr S)): read the code in
          -- place (STRNPOS) instead of building a one-character string just
          -- to take its code. The argument's own lowering is exactly
          -- "POS(<args>)" (see pos/hdstr below) unless it was hoisted.
          local a = args[1]
          if is_cons(a) and is_symbol(car(a)) and not env[car(a).name]
             and (car(a).name == "pos" or car(a).name == "hdstr") then
            local inner = cargs[1]:match("^POS%((.*)%)$")
            if inner then return "STRNPOS(" .. inner .. ")" end
          end
          return "STRN(" .. argstr .. ")"
        end
        if name == "n->string" and ar == 1 then return "NSTR(" .. argstr .. ")" end
        if name == "hdstr" and ar == 1 then return "POS(" .. argstr .. ", 0)" end
        if name == "shen.hds=?" and ar == 2 then return "HDS_EQ(" .. argstr .. ")" end
        if name == "shen.comb" and ar == 2 then return "COMB(" .. argstr .. ")" end
        if name == "shen.in->" and ar == 1 then return "HD(" .. argstr .. ")" end
        if name == "shen.<-out" and ar == 1 then return "HD(TL(" .. argstr .. "))" end
        if name == "shen.ccons?" and ar == 1 then return "CCONS_Q(" .. argstr .. ")" end
        if name == "<-address" and ar == 2 then return "ADDR(" .. argstr .. ")" end
        if name == "address->" and ar == 3 then return "ADSET(" .. argstr .. ")" end
        if name == "absvector?" and ar == 1 then
          return "getmetatable(" .. argstr .. ")==VMT"
        end
        if not tail and not LEAF[name] then
          return nt_call(callee_ref(name), argstr, #args)
        end
        return callee_ref(name) .. "(" .. argstr .. ")"
      else
        -- Arity mismatch at compile time: route through APP so dispatch uses
        -- the *current* runtime arity (FA[F[name]]) rather than the value of
        -- C.ARITY[name] captured at compile time. This matters whenever a
        -- function's arity changes between when a call site is compiled and
        -- when it executes -- e.g. when a later (define ...) redefines a
        -- function with a new arity (binary.shen redefines `complement` after
        -- tableauprolog.shen used it as a 6-arg Prolog predicate), or when
        -- Shen's `shen.update-lambdatable` evaluates a curry wrapper for the
        -- new arity *before* the new defun has been installed (depth.shen
        -- redefining `depth` from 3 to 4 args). Baking the stale arity into
        -- PARTIAL / over-app expressions would silently produce wrong-arity
        -- residual closures.
        if not tail then
          return nt_call("APP", symlit(name) .. (#args > 0 and (", " .. argstr) or ""), #args + 1)
        end
        if #args == 0 then return "APP(" .. symlit(name) .. ")" end
        return "APP(" .. symlit(name) .. ", " .. argstr .. ")"
      end
    else
      -- unknown arity (typically a forward reference: a function defined
      -- later in the same file) -> late-bound fixed-arity dispatch
      return unknown_call(name, argstr, #args, tail)
    end
  else
    local cur = curried_call(form, env, tail, #cargs == 1 and cargs[1] or nil)
    if cur and not (hoist and NTCOUNT ~= n0) then return cur end
    -- head is a bound variable or a compound expression -> generic apply
    local hv = cexpr(head, env)
    if hoist and NTCOUNT ~= n0 then
      hv = hoist_args(hv)
      argstr = table.concat(cargs, ", ")
    end
    local app = app_name(#args)
    if not tail then
      return nt_call(app, hv .. (#args > 0 and (", " .. argstr) or ""), #args + 1)
    end
    if #args == 0 then return "APP(" .. hv .. ")" end
    return app .. "(" .. hv .. ", " .. argstr .. ")"
  end
end

-- Tail recursion modulo cons (#58). A function whose self-calls are all in
-- tail position OR are the cdr of a tail-position (cons H (self ...)) -- the
-- `[X | (f Xs)]` list-builder shape -- compiles its body as
--     TSTEP(m, a1..an)
-- and installs  impl(a1..an) = return TSTEP(false, a1..an).
-- With m false (the first call), every tail position behaves exactly as in
-- ordinary codegen, and a (cons H (self args)) site tail-calls
-- TLOOP(H, args). TLOOP allocates the first cell and iterates TSTEP(true, ..):
-- with m true a cons site returns TRMC_C (append a cell holding H, go on
-- with args), a plain self-call returns TRMC_T (go on with args), and any
-- other value is the list's tail, linked into the last cell before TLOOP
-- returns the head. The cells are fresh and unreachable from anything else until TLOOP
-- returns, so filling their cdrs in place is unobservable -- the argument
-- prims.lua's native append / shen.reverse-help already rely on.
--
-- One Lua frame per output element becomes a loop LuaJIT can trace (the
-- `[X | (f ...)]` shape otherwise aborts with "register coalescing too
-- complex" / down-recursion), and deep builders no longer consume stack.
-- Stack behaviour is otherwise unchanged: until a cell exists, base-case
-- tail calls are real tail calls (so mutual tail recursion through a
-- builder's base case stays constant-space), and once cells exist the
-- original was already non-tail. No goto: works on every host.
--
-- The building-mode handoff is ONE return value (the marker); the new cell's
-- car and the next arguments travel in chunk-level upvalues TH, T1..Tn,
-- stored after every sub-expression has been evaluated and read by TLOOP
-- immediately after TSTEP returns, so nothing can run in between. TLOOP
-- clears the handoff slots before the next step, so neither a normal return
-- nor an error keeps heads/arguments reachable through the installed function.
-- Returning them as multiple results instead made LuaJIT abort traces that
-- returned through TSTEP ("NYI: register coalescing too complex").
local function trmc_site(h, cargs, marker)
  local vals, slots = {}, {}
  if h then vals[1] = h; slots[1] = "TH" end
  for i = 1, #cargs do vals[#vals + 1] = cargs[i]; slots[#slots + 1] = "T" .. i end
  local names = {}
  for i = 1, #vals do names[i] = gen("r") end
  local nl = table.concat(names, ", ")
  local direct
  if marker == "TRMC_C" then
    direct = "TLOOP(" .. nl .. ")"
  else
    direct = "TSTEP(false" .. (#names > 0 and (", " .. nl) or "") .. ")"
  end
  local bind, store = "", ""
  if #names > 0 then
    bind = "local " .. nl .. " = " .. table.concat(vals, ", ") .. "; "
    store = table.concat(slots, ", ") .. " = " .. nl .. "; "
  end
  return "do " .. bind .. "if " .. SELF.mode .. " then " .. store .. "return "
         .. marker .. " end return " .. direct .. " end"
end

-- (cons H (self args)) in tail position of a TRMC body -> trmc_site.
local function try_trmc_cons(form, env)
  if not (SELF and SELF.trmc) then return nil end
  local head = car(form)
  if not (is_symbol(head) and head.name == "cons" and not env["cons"]) then return nil end
  local rest = cdr(form)
  if not (is_cons(rest) and is_cons(cdr(rest)) and cdr(cdr(rest)) == NIL) then return nil end
  local call = car(cdr(rest))
  if not (is_cons(call) and is_symbol(car(call)) and car(call).name == SELF.name
          and not env[SELF.name]) then
    return nil
  end
  local args = to_array(cdr(call))
  if #args ~= SELF.arity then return nil end
  SELF.used = true
  -- KL evaluates cons's arguments left to right: H, then the call's args.
  local hc = cexpr(car(rest), env)
  local cargs = {}
  for i = 1, #args do cargs[i] = cexpr(args[i], env) end
  return trmc_site(hc, cargs, "TRMC_C")
end

-- Tail-position DIRECT self-call with exact declared arity -> loop continue.
-- Returns the replacement statement string, or nil if this form is not a
-- lowerable self-call. Anything that doesn't match (calls through APP /
-- partials / variables, arity mismatches, shadowed name) keeps ordinary
-- codegen and still works: the loop only replaces the tail self-call; the
-- function value installed in F is unchanged.
-- A loop's accumulator, (f V (+ V E)) with E not a literal, may leave int32
-- range. Under dual-number LuaJIT (arm64) the loop's trace is specialised to an
-- int V, and once V is a double every iteration fails that guard and runs the
-- loop's head plus a side trace, about 10 times the cost of the loop itself.
-- ADDF and friends always give a double, so the trace is specialised to that.
local ACCUMULATOR = { ["+"] = "ADD", ["-"] = "SUB", ["*"] = "MUL" }
local function accumulator(form, lname, env, code)
  if not is_cons(form) or not is_symbol(car(form)) then return code end
  local helper = ACCUMULATOR[car(form).name]
  if not helper or env[car(form).name] then return code end
  local operands = to_array(cdr(form))
  if #operands ~= 2 then return code end
  local a, b = operands[1], operands[2]
  local function is_param(x) return is_symbol(x) and env[x.name] == lname end
  local other
  if is_param(a) then other = b
  elseif is_param(b) and helper ~= "SUB" then other = a
  else return code end
  if type(other) == "number" then return code end
  if code:sub(1, #helper + 1) ~= helper .. "(" then return code end
  return helper .. "F" .. code:sub(#helper + 1)
end

local function try_self_tail(form, env)
  if not SELF then return nil end
  local head = car(form)
  if not (is_symbol(head) and not env[head.name] and head.name == SELF.name) then
    return nil
  end
  local args = to_array(cdr(form))
  if #args ~= SELF.arity then return nil end
  SELF.used = true
  if SELF.trmc then
    -- TRMC step body: a plain tail self-call continues the builder loop
    -- (building) or is an ordinary tail call of the step (not building).
    local cargs = {}
    for i = 1, #args do cargs[i] = cexpr(args[i], env) end
    return trmc_site(nil, cargs, "TRMC_T")
  end
  if #args == 0 then return "goto tco" end
  local cargs = {}
  for i = 1, #args do
    cargs[i] = accumulator(args[i], SELF.lnames[i], env, cexpr(args[i], env))
  end
  return table.concat(SELF.lnames, ", ") .. " = "
         .. table.concat(cargs, ", ") .. "; goto tco"
end

-- detect a long (cons A (cons B ... TAIL)) spine and flatten it into a single
-- MKLIST({...}, tail) call, to avoid Lua's expression-nesting depth limit.
local function cons_chain(form)
  local elems = {}
  local cur = form
  while is_cons(cur) and is_symbol(car(cur)) and car(cur).name == "cons"
        and is_cons(cdr(cur)) and is_cons(cdr(cdr(cur))) and cdr(cdr(cdr(cur))) == NIL do
    elems[#elems+1] = car(cdr(cur))
    cur = car(cdr(cdr(cur)))
  end
  return elems, cur  -- elems (in order), final tail form
end

-- ------------------------------------------------------------------
-- constant folding of pure-data (cons ...) trees.
-- A form is constant data if it is an atom, a non-shadowed symbol, or
-- (cons A B) where A and B are constant data.  Such trees (quoted lists,
-- the giant kernel arity table, test-banner rcons forms) are built once at
-- compile time and referenced via the KDATA side table — this avoids Lua's
-- ~200-level expression-nesting parser limit and shrinks generated code.
-- KL cons cells are immutable, so sharing the constant is safe.
-- ------------------------------------------------------------------
C.KDATA = {}

-- When set, literal hoisting goes through the self-contained MKTREE
-- blueprint instead of the KDATA side table. Chunks compiled this way are
-- relocatable — no baked-in KDATA indices — which is what boot.lua's fasl
-- recorder needs to make cached user-program chunks replayable in sessions
-- whose KDATA population differs (e.g. nested loads, skipped typechecks).
C.NO_KDATA = false

-- Original spine-only const hoisting (kept for backward behavior on explicit (cons ...) forms).
local function const_count(form, env)
  local t = type(form)
  if t=="number" or t=="string" or t=="boolean" then return 1 end
  if form == NIL then return 1 end
  if is_symbol(form) then
    if env[form.name] then return nil end
    return 1
  end
  if is_cons(form) and is_symbol(car(form)) and car(form).name=="cons"
     and not env["cons"]
     and is_cons(cdr(form)) and is_cons(cdr(cdr(form))) and cdr(cdr(cdr(form)))==NIL then
    local a = const_count(car(cdr(form)), env); if not a then return nil end
    local b = const_count(car(cdr(cdr(form))), env); if not b then return nil end
    return a + b + 1
  end
  return nil
end
local function const_build(form)
  if is_cons(form) then
    return cons(const_build(car(cdr(form))), const_build(car(cdr(cdr(form)))))
  end
  return form
end
local function try_const(form, env)
  if C.NO_KDATA then return nil end
  if not (is_cons(form) and is_symbol(car(form)) and car(form).name=="cons") then return nil end
  local n = const_count(form, env)
  if n and n >= 24 then
    local v = const_build(form)
    local idx = #C.KDATA + 1
    C.KDATA[idx] = v
    return "KDATA[" .. idx .. "]"
  end
  return nil
end

-- General literal data hoisting for (cons ...) trees used as arguments
-- (e.g. embedded source forms passed to shen.record-kl in 42 stlib, giant
-- arity tables, etc.). A form is "literal data" only if it self-evaluates:
-- atoms / unbound symbols / NIL, or a `(cons L R)` call whose subtrees are
-- literal data. Crucially this MUST NOT match other calls like `(set ...)`,
-- `(shen.record-kl ...)`, or `(lambda ...)` — those have side effects /
-- semantics and cannot be replaced by their AST as a constant.
local function is_lit(form, env)
  local t = type(form)
  if t=="number" or t=="string" or t=="boolean" then return true end
  if form == NIL then return true end
  if is_symbol(form) then return not env[form.name] end
  if is_cons(form) then
    -- Only a (cons L R) call counts as data construction.
    -- The cons cell representing this call has shape:
    --   cons(cons-sym, cons(L, cons(R, NIL)))
    local head = form[1]
    if not (is_symbol(head) and head.name == "cons" and not env["cons"]) then
      return false
    end
    local rest = form[2]
    if not is_cons(rest) then return false end
    local rest2 = rest[2]
    if not is_cons(rest2) then return false end
    if rest2[2] ~= NIL then return false end
    return is_lit(rest[1], env) and is_lit(rest2[1], env)
  end
  return false
end
local function lit_count(form)
  if not is_cons(form) then return 1 end
  -- count cons-call nodes via the L and R arguments only
  local rest = form[2]
  return 1 + lit_count(rest[1]) + lit_count(rest[2][1])
end
-- Build the runtime cons tree value from a (cons L R) form recursively.
local function lit_build(form)
  if not is_cons(form) then return form end
  local rest = form[2]
  return cons(lit_build(rest[1]), lit_build(rest[2][1]))
end
local function try_lit_const(form, env)
  if C.NO_KDATA then return nil end
  if not is_cons(form) then return nil end
  if not is_lit(form, env) then return nil end
  local n = lit_count(form)
  if n >= 24 then
    local idx = #C.KDATA + 1
    C.KDATA[idx] = lit_build(form)
    return "KDATA[" .. idx .. "]"
  end
  return nil
end

-- ------------------------------------------------------------------
-- Deep cons-tree compilation.
--
-- A KLambda expression like `(cons A (cons B (cons (cons ...) ...)))` compiles
-- naively into deeply-nested `F["cons"](_, F["cons"](_, F["cons"](_, _)))`
-- expressions. Lua's parser refuses to compile expressions nested past about
-- 200 levels, so the 42 stlib's giant `shen.record-kl <name> <source-tree>`
-- calls (some have tree depth ~216 and ~7000 cons cells) blow up at load.
--
-- The fix: emit deep cons-trees through a flat blueprint array consumed by
-- the runtime helper `MKTREE`. The blueprint contains:
--   * `'v', <leaf-value-expr>` for each leaf (atom, unbound symbol,
--     literal cons subtree hoisted via KDATA, or non-cons-call subexpr like
--     `(protect Var)`), and
--   * `'c'` to pop the top two stack entries and replace them with a cons cell.
-- The whole expression becomes a single shallow call to MKTREE.
-- ------------------------------------------------------------------
local function count_cons_nodes(form)
  if not is_cons(form) then return 0 end
  if not (is_symbol(form[1]) and form[1].name == "cons") then return 0 end
  local rest = form[2]
  if not (is_cons(rest) and is_cons(rest[2]) and rest[2][2] == NIL) then return 0 end
  return 1 + count_cons_nodes(rest[1]) + count_cons_nodes(rest[2][1])
end

local function compile_cons_tree(form, env)
  local ops = {}
  local function visit(f)
    if is_cons(f) then
      -- prefer hoisting fully-literal subtrees as KDATA (one stack push)
      local hoisted = try_lit_const(f, env)
      if hoisted then
        ops[#ops+1] = "'v', " .. hoisted
        return
      end
      -- (cons L R) call: recurse into both halves, then emit 'c'
      if is_symbol(f[1]) and f[1].name == "cons" and not env["cons"] then
        local rest = f[2]
        if is_cons(rest) and is_cons(rest[2]) and rest[2][2] == NIL then
          visit(rest[1])
          visit(rest[2][1])
          ops[#ops+1] = "'c'"
          return
        end
      end
    end
    -- arbitrary leaf expression (constant, symbol, or non-cons call like `(protect V)`)
    ops[#ops+1] = "'v', " .. cexpr(f, env)
  end
  visit(form)
  return "MKTREE({" .. table.concat(ops, ", ") .. "})"
end

-- ------------------------------------------------------------------
-- trap-error peephole (shen-scheme emit-trap-error-optimize).
-- (trap-error (value X) (lambda E H)) and the same for <-vector / <-address,
-- when E is unused in H, become a non-throwing lookup. pcall is a LuaJIT
-- trace barrier; the kernel uses this pattern for unbound globals and empty
-- property-vector buckets.
-- ------------------------------------------------------------------
local function mentions_name(form, name, shadowed)
  if not is_cons(form) then
    return is_symbol(form) and form.name == name and not shadowed[name]
  end
  local head = form[1]
  if is_symbol(head) then
    local op = head.name
    if op == "let" and not shadowed["let"] then
      local var = car(cdr(form))
      local val = car(cdr(cdr(form)))
      local body = car(cdr(cdr(cdr(form))))
      if mentions_name(val, name, shadowed) then return true end
      local nb = {}; for k,v in pairs(shadowed) do nb[k] = v end
      if is_symbol(var) then nb[var.name] = true end
      return mentions_name(body, name, nb)
    elseif op == "lambda" and not shadowed["lambda"] then
      local var = car(cdr(form))
      local body = car(cdr(cdr(form)))
      local nb = {}; for k,v in pairs(shadowed) do nb[k] = v end
      if is_symbol(var) then nb[var.name] = true end
      return mentions_name(body, name, nb)
    end
  end
  local cur = form
  while is_cons(cur) do
    if mentions_name(cur[1], name, shadowed) then return true end
    cur = cur[2]
  end
  return false
end

local function const_lua(form, env)
  if form == NIL then return "NIL" end
  local t = type(form)
  if t == "number" then return cnum(form) end
  if t == "boolean" then return form and "true" or "false" end
  if t == "string" then return qstr(form) end
  if is_symbol(form) and not env[form.name] then return symlit(form.name) end
  return nil
end

-- Compiling a form and then throwing away its text must throw away what compiling
-- left behind as well. Above all CCACHE: a cached accessor names a local whose
-- declaration was in the discarded text, and reading it afterwards reads an undeclared
-- global, so nil, with no error. Returns the function that undoes the attempt. The
-- attempt runs with a child CCACHE, which it restores on either outcome.
local function compile_attempt()
  local cc, fnl = CCACHE, FNL
  local np, npt, pt, nloc, nosplit = fnl.np, fnl.npt, fnl.pt, fnl.nloc, fnl.nosplit
  local nbodies, ctx_nt, ctx_sd = CTX and #CTX.cbodies, CTX and CTX.nt, CTX and CTX.sd
  local ntcount, tcount, tailpre = NTCOUNT, TCOUNT, TAILPRE
  local hoist, nhoist, hpure = HOIST, HOIST and #HOIST.out, HOIST and HOIST.pure
  local self_, self_used = SELF, SELF and SELF.used
  local nfref = FREF_LIST and #FREF_LIST
  CCACHE = child_cache()
  local function keep() CCACHE = cc end
  local function undo()
    CCACHE = cc
    fnl.np, fnl.npt, fnl.pt, fnl.nloc, fnl.nosplit = np, npt, pt, nloc, nosplit
    if CTX then
      for i = #CTX.cbodies, nbodies + 1, -1 do CTX.cbodies[i] = nil end
      CTX.nt, CTX.sd = ctx_nt, ctx_sd
    end
    NTCOUNT, TCOUNT, TAILPRE = ntcount, tcount, tailpre
    if hoist then
      for i = #hoist.out, nhoist + 1, -1 do hoist.out[i] = nil end
      hoist.pure = hpure
    end
    if self_ then self_.used = self_used end
    if FREF_LIST then
      for i = #FREF_LIST, nfref + 1, -1 do
        FREF_MAP[FREF_LIST[i].name] = nil
        FREF_LIST[i] = nil
      end
    end
  end
  return undo, keep
end

local try_trap_opt_body
local function try_trap_opt(form, env)
  local undo, keep = compile_attempt()
  local r = try_trap_opt_body(form, env)
  if r == nil then undo() else keep() end
  return r
end

try_trap_opt_body = function(form, env)
  if not (is_cons(form) and is_symbol(form[1]) and form[1].name == "trap-error"
          and not env["trap-error"]) then
    return nil
  end
  local expr = car(cdr(form))
  local handler = car(cdr(cdr(form)))
  if not (is_cons(handler) and is_symbol(handler[1]) and handler[1].name == "lambda"
          and not env["lambda"]) then
    return nil
  end
  local var = car(cdr(handler))
  local body = car(cdr(cdr(handler)))
  if not is_symbol(var) then return nil end
  if mentions_name(body, var.name, {}) then return nil end
  if not is_cons(expr) then return nil end
  local eh = expr[1]
  if not (is_symbol(eh) and not env[eh.name]) then return nil end
  local default = const_lua(body, env)
  if not default then
    default = "function() return " .. cexpr(body, env) .. " end"
  end
  -- Operands must not raise (shen-scheme note; bifrost trap-error-operand-raises).
  -- Variables and literals are safe; (<-vector (simple-error "boom") 1) is not.
  local function safe_op(form)
    if form == NIL then return true end
    local t = type(form)
    if t == "number" or t == "boolean" or t == "string" then return true end
    return is_symbol(form)
  end
  if eh.name == "value" then
    local x = car(cdr(expr))
    if not safe_op(x) then return nil end
    if is_symbol(x) and not env[x.name] then
      return "VALUE_OR_S(" .. qstr(x.name) .. ", " .. default .. ")"
    end
    return "VALUE_OR(" .. cexpr(x, env) .. ", " .. default .. ")"
  elseif eh.name == "<-vector" then
    local v = car(cdr(expr))
    local n = car(cdr(cdr(expr)))
    if not (safe_op(v) and safe_op(n)) then return nil end
    return "VEC_OR(" .. cexpr(v, env) .. ", " .. cexpr(n, env) .. ", " .. default .. ")"
  elseif eh.name == "<-address" then
    local v = car(cdr(expr))
    local n = car(cdr(cdr(expr)))
    if not (safe_op(v) and safe_op(n)) then return nil end
    return "ADDR_OR(" .. cexpr(v, env) .. ", " .. cexpr(n, env) .. ", " .. default .. ")"
  elseif eh.name == "get" then
    local x = car(cdr(expr))
    local y = car(cdr(cdr(expr)))
    local z = car(cdr(cdr(cdr(expr))))
    if not (safe_op(x) and safe_op(y) and safe_op(z)) then return nil end
    return "GET_OR(" .. cexpr(x, env) .. ", " .. cexpr(y, env) .. ", "
           .. cexpr(z, env) .. ", " .. default .. ")"
  end
  return nil
end

-- ------------------------------------------------------------------
-- freeze-let failure continuations (see CONT).
-- ------------------------------------------------------------------
local function analyze_cont(form, cname, env, tailpos)
  if not is_cons(form) then
    if is_symbol(form) and form.name == cname then
      return true, 0, 1, 0
    end
    return false, 0, 0, 0
  end
  local head = car(form)
  if is_symbol(head) and not env[head.name] then
    local op = head.name
    if op == "thaw" then
      local args = to_array(cdr(form))
      if #args == 1 and is_symbol(args[1]) and args[1].name == cname then
        if tailpos then return false, 1, 0, 0 end
        return false, 1, 0, 1
      end
    elseif op == "let" then
      local var = car(cdr(form))
      local val = car(cdr(cdr(form)))
      local body = car(cdr(cdr(cdr(form))))
      local e1, t1, o1, n1 = analyze_cont(val, cname, env, false)
      if is_symbol(var) and var.name == cname then
        return e1, t1, o1, n1
      end
      local e2, t2, o2, n2 = analyze_cont(body, cname, env, tailpos)
      return e1 or e2, t1 + t2, o1 + o2, n1 + n2
    elseif op == "lambda" then
      local var = car(cdr(form))
      local body = car(cdr(cdr(form)))
      if is_symbol(var) and var.name == cname then return false, 0, 0, 0 end
      local e, t, o, n = analyze_cont(body, cname, env, false)
      if t > 0 or o > 0 then return true, t, o, n end
      return e, t, o, n
    elseif op == "freeze" then
      local body = car(cdr(form))
      local e, t, o, n = analyze_cont(body, cname, env, false)
      if t > 0 or o > 0 then return true, t, o, n end
      return e, t, o, n
    elseif op == "trap-error" then
      local e1, t1, o1, n1 = analyze_cont(car(cdr(form)), cname, env, false)
      local e2, t2, o2, n2 = analyze_cont(car(cdr(cdr(form))), cname, env, false)
      if t1 + t2 > 0 or o1 + o2 > 0 then return true, t1 + t2, o1 + o2, n1 + n2 end
      return e1 or e2, t1 + t2, o1 + o2, n1 + n2
    elseif op == "if" then
      local test = car(cdr(form))
      local th = car(cdr(cdr(form)))
      local rest = cdr(cdr(cdr(form)))
      local el = is_cons(rest) and car(rest) or nil
      local e, t, o, n = analyze_cont(test, cname, env, false)
      local e2, t2, o2, n2 = analyze_cont(th, cname, env, tailpos)
      e, t, o, n = e or e2, t + t2, o + o2, n + n2
      if el then
        local e3, t3, o3, n3 = analyze_cont(el, cname, env, tailpos)
        e, t, o, n = e or e3, t + t3, o + o3, n + n3
      end
      return e, t, o, n
    elseif op == "cond" then
      local e, t, o, n = false, 0, 0, 0
      local cur = cdr(form)
      while is_cons(cur) do
        local cl = cur[1]
        local e1, t1, o1, n1 = analyze_cont(car(cl), cname, env, false)
        local e2, t2, o2, n2 = analyze_cont(car(cdr(cl)), cname, env, tailpos)
        e, t, o, n = e or e1 or e2, t + t1 + t2, o + o1 + o2, n + n1 + n2
        cur = cur[2]
      end
      return e, t, o, n
    elseif op == "do" then
      local forms = to_array(cdr(form))
      local e, t, o, n = false, 0, 0, 0
      for i = 1, #forms do
        local e1, t1, o1, n1 = analyze_cont(forms[i], cname, env, tailpos and i == #forms)
        e, t, o, n = e or e1, t + t1, o + o1, n + n1
      end
      return e, t, o, n
    elseif op == "and" or op == "or" then
      local a = car(cdr(form)); local b = car(cdr(cdr(form)))
      local e1, t1, o1, n1 = analyze_cont(a, cname, env, false)
      local e2, t2, o2, n2 = analyze_cont(b, cname, env, tailpos)
      return e1 or e2, t1 + t2, o1 + o2, n1 + n2
    elseif op == "type" then
      return analyze_cont(car(cdr(form)), cname, env, tailpos)
    end
  end
  if is_symbol(head) and head.name == cname then
    return true, 0, 1, 0
  end
  local e, t, o, n = false, 0, 0, 0
  local cur = form
  while is_cons(cur) do
    local e1, t1, o1, n1 = analyze_cont(cur[1], cname, env, false)
    e, t, o, n = e or e1, t + t1, o + o1, n + n1
    cur = cur[2]
  end
  return e, t, o, n
end

local function lookup_cont(name)
  for i = #CONT, 1, -1 do
    if CONT[i].name == name then return CONT[i] end
  end
end

local function snapshot_env(eform, env)
  if not SELF then return env, "" end
  local fv = {}
  collect_free(eform, env, {}, fv)
  local newenv = {}; for k, v in pairs(env) do newenv[k] = v end
  local stmts = {}
  local params = {}
  for i = 1, #SELF.lnames do params[SELF.lnames[i]] = true end
  for kname in pairs(fv) do
    local ln = env[kname]
    if type(ln) == "string" and params[ln] then
      local cap = gen("c")
      FNL.nloc = FNL.nloc + 1
      stmts[#stmts + 1] = "local " .. cap .. " = " .. ln .. ";"
      newenv[kname] = cap
    end
  end
  return newenv, table.concat(stmts, " ")
end

local function try_cont_thaw(form, env, tail)
  if not is_cons(form) then return nil end
  local h = form[1]
  if not (is_symbol(h) and h.name == "thaw" and not env["thaw"]) then return nil end
  local rest = form[2]
  if not (is_cons(rest) and rest[2] == NIL and is_symbol(rest[1])) then return nil end
  local rec = lookup_cont(rest[1].name)
  if not rec then return nil end
  if rec.kind == "inline" then
    if tail then return ctail(rec.expr, rec.env) end
    return cexpr(rec.expr, rec.env)
  end
  if rec.kind == "goto" and tail then
    return "goto " .. rec.label
  end
  return nil
end

local function try_lower_freeze_let(var, val, body, env)
  -- SHEN_FREEZE_CONT=off keeps BIND/THAW (A/B for load/compile benches).
  if os.getenv("SHEN_FREEZE_CONT") == "off" then return nil end
  if not is_symbol(var) then return nil end
  if not (is_cons(val) and is_symbol(val[1]) and val[1].name == "freeze"
          and not env["freeze"]) then
    return nil
  end
  local eform = car(cdr(val))
  local escapes, nthaw, nother, nontail = analyze_cont(body, var.name, env, true)
  if escapes or nother > 0 or nthaw == 0 then return nil end
  local freeze_env, snap = snapshot_env(eform, env)
  if nthaw == 1 then
    CONT[#CONT + 1] = { name = var.name, kind = "inline", expr = eform, env = freeze_env }
    local s = ctail(body, env)
    CONT[#CONT] = nil
    return (snap ~= "" and (snap .. " ") or "") .. s
  end
  if nontail > 0 or not HAS_GOTO or WIDE then return nil end
  local rec = {
    name = var.name, kind = "goto", expr = eform, env = freeze_env,
    label = gen("fail"),
  }
  CONT[#CONT + 1] = rec
  local body_s = ctail(body, env)
  CONT[#CONT] = nil
  -- Inner `do` so a `return` in the body is the last statement of its block;
  -- `goto fail` still reaches the label after (same idiom as ::tco::).
  return (snap ~= "" and (snap .. " ") or "")
         .. "do " .. body_s .. " end ::" .. rec.label .. ":: "
         .. ctail(eform, freeze_env)
end

local function push_inline_cont()
  local saved = CONT
  local f = {}
  for i = 1, #CONT do
    if CONT[i].kind == "inline" then f[#f + 1] = CONT[i] end
  end
  CONT = f
  return saved
end

-- Wide mode (C.compile_top(form, true)): the code shape for a defun whose
-- ordinary Lua exceeded a Lua limit (200 locals, 60 upvalues, 250 registers).
-- prims.lua recompiles only such defuns this way, so everything that loads
-- today keeps its exact code. In wide mode:
--   * a hoisted body (KC function) with more than WIDE_CAPS captures takes
--     ONE table T and reads T[i]; narrower ones whose captures are not plain
--     names (T[i] from an enclosing wide body) get fresh parameter names;
--   * a lambda closing over more than WIDE_UPVALS outer names is hoisted the
--     same way and built by LAMW(KC[i], {captures});
--   * let chains split at WIDE_SPLIT_LOCALS, passing a wide live set as T;
--   * multi-thaw failure continuations stay BIND/THAW closures instead of a
--     goto label, so no label pins a let chain to one function.
-- Captured values are immutable KL bindings, so copying them into T at the
-- use site observes exactly what the parameter form did.
local WIDE_CAPS = 24
local WIDE_UPVALS = 40
local WIDE_SPLIT_LOCALS = 80

-- see the lambda case of cexpr; deeper than any curried chain in the kernel
local CURRY_DEPTH = 32
-- Deepest lambda group compiled as one function; parameters hold registers.
local MAX_UNCURRY = 4
C.UNCURRY = os.getenv("SHEN_UNCURRY") ~= "off"
C.HOIST_LAMBDA = os.getenv("SHEN_HOIST_LAMBDA") ~= "off"

local function is_ident(s)
  return type(s) == "string" and s:match("^[%a_][%w_]*$") ~= nil
end

-- How a hoisted body receives `lnames` (sorted Lua expressions): returns the
-- body's parameter list, the call-site argument list, an expr -> expr remap
-- for the body's env (nil = identity), and the number of parameter slots.
local function capture_plan(lnames)
  local joined = table.concat(lnames, ", ")
  if not WIDE then return joined, joined, nil, #lnames end
  local remap = {}
  if #lnames > WIDE_CAPS then
    local t = gen("T")
    for i, ln in ipairs(lnames) do remap[ln] = t .. "[" .. i .. "]" end
    return t, "{" .. joined .. "}", remap, 1
  end
  local plain = true
  for _, ln in ipairs(lnames) do
    if not is_ident(ln) then plain = false; break end
  end
  if plain then return joined, joined, nil, #lnames end
  local ps = {}
  for i, ln in ipairs(lnames) do ps[i] = gen("q"); remap[ln] = ps[i] end
  return table.concat(ps, ", "), joined, remap, #lnames
end

local function remap_env(env, remap)
  if not remap then return env end
  local e = {}
  for k, v in pairs(env) do e[k] = remap[v] or v end
  return e
end

-- after push_inline_cont: inline records expand inside the hoisted body, so
-- their envs must see the body's names too
local function remap_cont(remap)
  if not remap then return end
  for i = 1, #CONT do
    local r = CONT[i]
    CONT[i] = { name = r.name, kind = r.kind, expr = r.expr, env = remap_env(r.env, remap) }
  end
end

-- Lua names a hoisted KC body must take as parameters. Beyond the form's own
-- free variables, an inline freeze-let thawed inside the form is expanded
-- there with ITS env, so the freeze body's free variables must be passed in
-- too (they are locals of the enclosing function, not visible from KC).
local function kc_lnames(form, env)
  local set = {}
  local fv = {}
  collect_free(form, env, {}, fv)
  for k in pairs(fv) do set[env[k]] = true end
  local pending, seen = { form }, {}
  while #pending > 0 do
    local f = table.remove(pending)
    for i = 1, #CONT do
      local rec = CONT[i]
      if rec.kind == "inline" and not seen[rec] and mentions_name(f, rec.name, {}) then
        seen[rec] = true
        local rfv = {}
        collect_free(rec.expr, rec.env, {}, rfv)
        for k in pairs(rfv) do set[rec.env[k]] = true end
        pending[#pending + 1] = rec.expr
      end
    end
  end
  local lnames = {}
  for ln in pairs(set) do lnames[#lnames + 1] = ln end
  table.sort(lnames)
  return lnames
end

-- Compile `form` (tail-compiled) as a constant chunk-scope KC function taking
-- its free variables as parameters; returns the `KC[i](params)` call. The
-- body is a SEPARATE Lua function: no `goto tco` (SELF cleared), no goto-kind
-- failure continuations, no impl-local fN refs, and its own local budget.
--
-- Counted calls (see NT_SRC): a value-position control form's body runs
-- inside the enclosing frame, so its calls count for the enclosing function,
-- and the KC call is itself counted when the body calls anything that may
-- run Shen code. A split let chain (`own`) is tail-called: the enclosing
-- frame is gone, so the KC body counts itself.
local function hoist_kc(form, env, lnames, own)
  lnames = lnames or kc_lnames(form, env)
  local params, args, remap, nslots = capture_plan(lnames)
  local saved_self = SELF
  local saved_h, saved_cc, saved_fnl = HOIST, CCACHE, FNL
  local saved_cont = push_inline_cont()
  remap_cont(remap)
  local saved_impl, saved_cnt = IN_IMPL, CNT
  local saved_value = VALUE_BODY
  VALUE_BODY, VALUE_NEXT = VALUE_NEXT, false
  SELF = nil; HOIST = nil; CCACHE = {}; FNL = new_fnl(true, nslots); IN_IMPL = false
  local owner
  if own then
    owner = { used = false, tok = "\1" .. gen("k") .. "\1" }
    CNT = { owner = owner, ret = true }
  else
    CNT = CNT and { owner = CNT.owner, ret = false }
  end
  local n0, t0 = NTCOUNT, TCOUNT
  local body_stmts = ctail(form, remap_env(env, remap))
  if FNL.pt then body_stmts = "local PT = {}; " .. body_stmts end
  SELF = saved_self; HOIST = saved_h; CCACHE = saved_cc; FNL = saved_fnl
  CONT = saved_cont; IN_IMPL = saved_impl; CNT = saved_cnt
  VALUE_BODY = saved_value
  local idx = #CTX.cbodies + 1
  if owner and owner.used then
    local dv = gen("d")
    CTX.sd = true
    body_stmts = "local " .. dv .. " = SD[1]; if " .. dv .. " >= " .. SEG_FRAMES
      .. " then return SEG(KC[" .. idx .. "]" .. (params ~= "" and (", " .. params) or "")
      .. ") end; SD[1] = " .. dv .. " + 1; "
      .. (body_stmts:gsub(owner.tok, "SD[1] = " .. dv .. "; "))
  elseif owner then
    body_stmts = (body_stmts:gsub(owner.tok, ""))
  end
  CTX.cbodies[idx] = "function(" .. params .. ") " .. body_stmts .. " end"
  if not own and (NTCOUNT ~= n0 or TCOUNT ~= t0) and form ~= TAIL_FORM then
    return nt_call("KC[" .. idx .. "]", args, #lnames)
  end
  return "KC[" .. idx .. "](" .. args .. ")"
end

-- A long let chain in one Lua function (the kernel's pattern-matching KL for
-- a sequent rule with ~30 premises spends ~6 lets per premise) would exceed
-- Lua's 200-locals-per-function cap. Past this budget the rest of the chain
-- continues in a fresh KC function via a proper tail call. The margin covers
-- locals the budget does not see ahead of time (call-chain flattening).
local LET_SPLIT_LOCALS = 120

local function try_split_let(form, env)
  if not CTX or FNL.nosplit then return nil end
  local used = FNL.nloc + (IN_IMPL and #FREF_LIST or 0)
  if used < (WIDE and WIDE_SPLIT_LOCALS or LET_SPLIT_LOCALS) then return nil end
  -- a goto-kind failure continuation's label lives in this function
  for i = 1, #CONT do
    if CONT[i].kind == "goto" then return nil end
  end
  -- a body that needs this many parameters would split again on its first
  -- let (wide mode passes them as one table instead)
  local lnames = kc_lnames(form, env)
  if not WIDE and #lnames >= LET_SPLIT_LOCALS then FNL.nosplit = true; return nil end
  return ret(hoist_kc(form, env, lnames, true))
end

-- A lambda that reads no outer local is a constant: built once when its defun
-- is loaded, in KC, instead of per evaluation. Creating a closure (FNEW) is a
-- bytecode LuaJIT cannot trace, so the defun creating one per iteration would
-- otherwise never compile. Only its identity changes: two evaluations of one
-- such lambda are now the same function.
local function hoist_closed(form, env, src)
  if not (CTX and C.HOIST_LAMBDA) then return src end
  local fv = {}
  collect_free(form, env, {}, fv)
  if next(fv) ~= nil then return src end
  local idx = #CTX.cbodies + 1
  CTX.cbodies[idx] = src
  return "KC[" .. idx .. "]"
end

-- The statements of a lambda body (`params`: its parameter list), compiled
-- as a function of its own that counts itself like a defun's impl (see
-- NT_SRC): a lambda called by a tail call holds no counted caller frame.
-- On the segment path it finds itself with debug.getinfo (SEGSELF).
local function counted_body(form, env, params)
  local saved_self, saved_h, saved_cc, saved_fnl = SELF, HOIST, CCACHE, FNL
  local saved_cont = push_inline_cont()
  local saved_impl, saved_cnt = IN_IMPL, CNT
  local saved_value = VALUE_BODY
  VALUE_BODY = false
  SELF = nil; HOIST = nil; CCACHE = {}; FNL = new_fnl(true, 1); IN_IMPL = false
  local owner = { used = false, tok = "\1" .. gen("k") .. "\1" }
  CNT = { owner = owner, ret = true }
  local body = ctail(form, env)
  VALUE_BODY = saved_value
  if FNL.pt then body = "local PT = {}; " .. body end
  SELF = saved_self; HOIST = saved_h; CCACHE = saved_cc; FNL = saved_fnl
  CONT = saved_cont; IN_IMPL = saved_impl; CNT = saved_cnt
  if not owner.used then return (body:gsub(owner.tok, "")) end
  CTX.sd = true
  local dv = gen("d")
  return "local " .. dv .. " = SD[1]; if " .. dv .. " >= " .. SEG_FRAMES
    .. " then local r = SEGSELF(" .. params .. "); return r end; SD[1] = "
    .. dv .. " + 1; " .. (body:gsub(owner.tok, "SD[1] = " .. dv .. "; "))
end

-- ------------------------------------------------------------------
-- cexpr : value position (returns a Lua expression string)
-- ------------------------------------------------------------------
function cexpr(form, env)
  if not is_cons(form) then
    if type(form)=="number" then return cnum(form) end
    return catom(form, env)
  end
  local head = car(form)
  -- Pattern-match accessor chains: reuse / bind hd-tl steps as locals when a
  -- statement-point hoist buffer is active (see the CSE block above ccall).
  if HOIST then
    local cn = try_chain(form, env)
    if cn then return cn end
  end
  if is_symbol(head) and head.name == "cons" and not env["cons"] then
    local k = try_const(form, env)
    if k then return k end
    -- If this is a deep cons-tree (would blow Lua's expression-nesting limit
    -- when compiled as nested F["cons"] calls), emit via the flat MKTREE
    -- blueprint instead. 60 nodes is well below the parser limit and gives
    -- the inline path a chance for moderately-sized forms.
    if count_cons_nodes(form) >= 60 then
      return compile_cons_tree(form, env)
    end
    local elems, tail = cons_chain(form)
    if #elems >= 16 then
      local parts = {}
      for i=1,#elems do parts[i] = cexpr(elems[i], env) end
      return "MKLIST({" .. table.concat(parts, ", ") .. "}, " .. cexpr(tail, env) .. ")"
    end
  end
  -- General large literal data (catches embedded source trees in stlib etc.)
  local k = try_lit_const(form, env)
  if k then return k end
  if is_symbol(head) and not env[head.name] then
    local op = head.name
    if op == "trap-error" then
      local opt = try_trap_opt(form, env)
      if opt then
        if HOIST then HOIST.pure = false end
        return opt
      end
    end
    if op == "if" or op == "cond" or op == "let" or op == "do"
       or op == "trap-error" or op == "and" or op == "or" then
      -- Control form in value position. The obvious codegen wraps the tail
      -- compilation in an IIFE `(function() ... end)()`, but that closure
      -- captures every in-scope local it references (6-9 upvalues in the
      -- typechecker) and is re-allocated on EVERY evaluation -- measured at
      -- ~1490 bytes/inference, 64% of all typechecker allocation.
      --
      -- Instead, hoist the body to a *constant* function that takes its free
      -- variables as parameters (same KB-table mechanism as `freeze`), and
      -- call it. A nested function with no upvalues is created once at chunk
      -- load, not per evaluation, so this allocates nothing per call. Compile
      -- the body FIRST so any nested freezes/control-forms claim lower KB
      -- indices before we take ours.
      if CTX then
        -- Compile the body FIRST so nested freezes/control-forms claim their KC
        -- indices before we take ours. The body references only its param free
        -- vars, globals, and KC (a load-time upvalue) -- never an impl local --
        -- so this stays a constant function with no per-call FNEW.
        -- Clear SELF: this body becomes a SEPARATE Lua function (KC[i]), so a
        -- self-call in here is not in impl's tail position and a `goto tco`
        -- would illegally cross the function boundary. Likewise reset the
        -- chain-hoist state: KC[i] has its own local budget, and locals cached
        -- in the enclosing function are not in scope here.
        -- the whole body of a freeze or a lambda is in tail position (see ccall)
        VALUE_NEXT = form ~= TAIL_FORM
        local call = hoist_kc(form, env)
        -- The KC call itself may raise or side-effect: later siblings in the
        -- enclosing statement must not hoist chains ahead of it.
        if HOIST then HOIST.pure = false end
        return call
      end
      -- No per-defun context (top-level eval chunk): fall back to the IIFE.
      -- (Clear SELF here too: the IIFE is a separate function.)
      local saved_self = SELF
      local saved_h, saved_cc, saved_fnl = HOIST, CCACHE, FNL
      local saved_cont = push_inline_cont()
      local saved_impl = IN_IMPL
      SELF = nil; HOIST = nil; CCACHE = {}; FNL = new_fnl(true); IN_IMPL = false
      local saved_value = VALUE_BODY
      VALUE_BODY = VALUE_BODY or form ~= TAIL_FORM
      local body_stmts = ctail(form, env)
      VALUE_BODY = saved_value
      if FNL.pt then body_stmts = "local PT = {}; " .. body_stmts end
      SELF = saved_self; HOIST = saved_h; CCACHE = saved_cc; FNL = saved_fnl
      CONT = saved_cont; IN_IMPL = saved_impl
      if HOIST then HOIST.pure = false end
      return "(function() " .. body_stmts .. " end)()"
    end
    -- For ordinary calls, opportunistically let-float a trailing let argument
    -- so that nested continuation-passing chains compile flat.
    local floated = try_let_float(form, env)
    if floated then return cexpr(floated, env) end
    if op == "lambda" then
      local v = car(cdr(form))
      local body = car(cdr(cdr(form)))
      -- A curried chain this deep (the kernel's lambda entry for an
      -- N+6-ary consume helper) nests one Lua function per lambda, past
      -- LuaJIT's 200 syntax levels. CURRY(n, f) builds the same curried
      -- closures at runtime and calls f with the n arguments as one table.
      local depth, inner, vars = 0, form, {}
      while is_cons(inner) and car(inner) == form[1] and is_symbol(car(cdr(inner)))
            and not is_cons(cdr(cdr(cdr(inner)))) do
        depth = depth + 1
        vars[depth] = car(cdr(inner))
        inner = car(cdr(cdr(inner)))
      end
      if depth > CURRY_DEPTH then
        local t = gen("T")
        local e2 = env
        for i = 1, depth do e2 = extend(e2, vars[i].name, t .. "[" .. i .. "]") end
        local saved_h, saved_impl, saved_cnt = HOIST, IN_IMPL, CNT
        HOIST = nil; IN_IMPL = false; CNT = nil   -- runs outside this frame
        local bodyc = fn_body_tail(inner, e2)
        HOIST = saved_h; IN_IMPL = saved_impl; CNT = saved_cnt
        return "CURRY(" .. depth .. ", function(" .. t .. ") return " .. bodyc .. " end)"
      end
      -- (lambda X (lambda Y B)) is one function of the whole group. Creating
      -- the inner closure had no effect but the allocation, and a call with
      -- every argument (CURn, APPn) now makes none. A partial application
      -- goes through PARTIAL, as for a defun.
      -- (Not in wide mode, which budgets each closure's upvalues below.)
      if depth >= 2 and depth <= MAX_UNCURRY and C.UNCURRY and not WIDE then
        local lns, e2 = {}, env
        for i = 1, depth do
          lns[i] = gen("v")
          e2 = extend(e2, vars[i].name, lns[i])
        end
        local plist = table.concat(lns, ", ")
        local fnsrc
        if CTX then
          fnsrc = "function(" .. plist .. ") " .. upart_guard(plist, depth)
            .. counted_body(inner, e2, plist) .. " end"
        else
          local saved_h, saved_impl, saved_cnt = HOIST, IN_IMPL, CNT
          HOIST = nil; IN_IMPL = false; CNT = nil   -- runs outside this frame
          local bodyc = fn_body_tail(inner, e2)
          HOIST = saved_h; IN_IMPL = saved_impl; CNT = saved_cnt
          fnsrc = "function(" .. plist .. ") " .. upart_guard(plist, depth) .. "return " .. bodyc .. " end"
        end
        return hoist_closed(form, env, "MKFUN(" .. depth .. ", " .. fnsrc .. ")")
      end
      local ln = gen("v")
      if WIDE and CTX then
        -- each distinct outer name the closure reads is one upvalue
        local fv = {}
        collect_free(form, env, {}, fv)
        local lnames, roots, nroots = {}, {}, 0
        for kname in pairs(fv) do
          local e = env[kname]
          lnames[#lnames + 1] = e
          local r = type(e) == "string" and e:match("^[%a_][%w_]*") or e
          if not roots[r] then roots[r] = true; nroots = nroots + 1 end
        end
        if nroots > WIDE_UPVALS then
          table.sort(lnames)
          local t = gen("T")
          local remap = {}
          for i, e in ipairs(lnames) do remap[e] = t .. "[" .. i .. "]" end
          local saved_h, saved_impl, saved_cont, saved_cnt = HOIST, IN_IMPL, CONT, CNT
          push_inline_cont(); remap_cont(remap)
          HOIST = nil; IN_IMPL = false; CNT = nil   -- runs outside this frame
          local bodyc = fn_body_tail(body, extend(remap_env(env, remap), v.name, ln))
          HOIST = saved_h; IN_IMPL = saved_impl; CONT = saved_cont; CNT = saved_cnt
          local idx = #CTX.cbodies + 1
          CTX.cbodies[idx] = "function(" .. ln .. ", " .. t .. ") return " .. bodyc .. " end"
          return "LAMW(KC[" .. idx .. "], {" .. table.concat(lnames, ", ") .. "})"
        end
      end
      local e2 = extend(env, v.name, ln)
      -- Deferred body: nothing inside may be hoisted to the creation site.
      -- Not impl-scope: `fN` locals live in impl, not this nested function.
      if CTX then
        -- a function of its own that counts itself, like a defun's impl
        return hoist_closed(form, env, lam1(ln, counted_body(body, e2, ln)))
      end
      local saved_h, saved_impl, saved_cnt = HOIST, IN_IMPL, CNT
      HOIST = nil; IN_IMPL = false; CNT = nil   -- runs outside this frame
      local bodyc = fn_body_tail(body, e2)
      HOIST = saved_h; IN_IMPL = saved_impl; CNT = saved_cnt
      return lam1(ln, "return " .. bodyc)
    elseif op == "freeze" then
      local body = car(cdr(form))
      if CTX then
        -- Hoist the freeze body to the chunk-scope KC table (a constant function
        -- built once at load), abstracting its free vars as params; BIND snapshots
        -- the current captures into a thunk at the use site. Putting the body in
        -- KC rather than a per-impl-call table means the function literal is
        -- created ONCE, not on every call to the enclosing defun -- which in the
        -- recursive typechecker was a major per-inference allocation source.
        local fv = {}
        collect_free(body, env, {}, fv)
        local lnames = {}
        for kname in pairs(fv) do lnames[#lnames+1] = env[kname] end
        table.sort(lnames)  -- stable order for caller / body
        local params, args, remap = capture_plan(lnames)
        -- Deferred body: nothing inside may be hoisted to the creation site.
        local saved_h, saved_impl, saved_cnt = HOIST, IN_IMPL, CNT
        local saved_cont = CONT
        if remap then push_inline_cont(); remap_cont(remap) end
        HOIST = nil; IN_IMPL = false; CNT = nil   -- runs outside this frame
        local body_str = fn_body_tail(body, remap_env(env, remap))
        HOIST = saved_h; IN_IMPL = saved_impl; CONT = saved_cont; CNT = saved_cnt
        local idx = #CTX.cbodies + 1
        CTX.cbodies[idx] = "function(" .. params .. ") return "
                           .. body_str .. " end"
        local call_args = (#lnames == 0) and "" or (", " .. args)
        return "BIND(KC[" .. idx .. "]" .. call_args .. ")"
      end
      local saved_h, saved_impl, saved_cnt = HOIST, IN_IMPL, CNT
      HOIST = nil; IN_IMPL = false; CNT = nil   -- runs outside this frame
      local bodyc = fn_body_tail(body, env)
      HOIST = saved_h; IN_IMPL = saved_impl; CNT = saved_cnt
      return "MKFUN(0, function() return " .. bodyc .. " end)"
    elseif op == "defun" then
      error("defun in expression position")
    elseif op == "type" then
      -- (type EXPR TYPE) : types erased at KL boundary -> just the expr
      return cexpr(car(cdr(form)), env)
    else
      local ct = try_cont_thaw(form, env, false)
      if ct then return ct end
      return ccall(form, env)
    end
  else
    local ct = try_cont_thaw(form, env, false)
    if ct then return ct end
    return ccall(form, env)
  end
end

-- Count sinking. A counting defun only needs its count on the paths that make
-- a non-tail call, and in pattern-matching code half the calls take a clause
-- that makes none: a function's leading tests run uncounted, and each branch
-- opens the count itself if it needs it. The segment path restarts the
-- function from the top, so everything before the count must be safe to run
-- twice: tests built from SINK_TEST primitives over variables and literals,
-- which change nothing (one that raises never reaches the count).
local SINK_TEST = {}
for _, n in ipairs({
  "=", ">", "<", ">=", "<=", "cons?", "number?", "string?", "symbol?",
  "boolean?", "empty?", "absvector?", "tuple?", "integer?", "variable?",
  "hd", "tl", "not", "and", "or", "if", "+", "-", "*",
}) do SINK_TEST[n] = true end
local function sink_test(form, env)
  if not is_cons(form) then return true end
  local h = car(form)
  if not (is_symbol(h) and not env[h.name] and SINK_TEST[h.name]) then return false end
  local cur = cdr(form)
  while is_cons(cur) do
    if not sink_test(car(cur), env) then return false end
    cur = cdr(cur)
  end
  return true
end
local function sinkable(form, env)
  if not is_cons(form) then return false end
  local h = car(form)
  if not (is_symbol(h) and not env[h.name]) then return false end
  if h.name == "if" then return sink_test(car(cdr(form)), env) end
  if h.name == "cond" then
    local cur = cdr(form)
    while is_cons(cur) do
      if not sink_test(car(car(cur)), env) then return false end
      cur = cdr(cur)
    end
    return true
  end
  return false
end
-- `form` in tail position of a counting defun with no count open yet.
sink_branch = function(form, env)
  local saved = CNT
  local owner = { used = false, tok = "\1" .. gen("k") .. "\1" }
  local sink = sinkable(form, env)
  CNT = { owner = owner, ret = true, sink = sink, params = saved.params }
  local undo, keep = compile_attempt()
  local src = ctail(form, env)
  if sink and owner.used then
    -- a test made a counted call after all: the count opens here. Starting over
    -- discards this text, so discard what compiling it left behind too.
    undo()
    sink = false
    CNT.sink = false
    owner.used = false
    src = ctail(form, env)
  else
    keep()
  end
  CNT = saved
  if sink or not owner.used then return (src:gsub(owner.tok, "")) end
  local dv = gen("d")
  return "local " .. dv .. " = SD[1]; if " .. dv .. " >= " .. SEG_FRAMES
    .. " then return SEG(impl" .. saved.params .. ") end; SD[1] = " .. dv .. " + 1; "
    .. (src:gsub(owner.tok, "SD[1] = " .. dv .. "; "))
end

-- ------------------------------------------------------------------
-- Statement-nesting depth ctail will emit for `form`, used to pick which
-- branch of an `if` gets nested inside the guard block (the other is emitted
-- FLAT after it -- see the if case in ctail below). Kernel pattern-match code
-- chains one (if TEST ...) per pattern element down the then-spine (and one
-- (and ...) per test inside the KC'd guard), so nesting the shallower branch
-- keeps total statement depth roughly the pattern's TREE depth instead of its
-- element COUNT -- which is what used to blow LuaJIT's ~200 "syntax levels".
-- This is only a heuristic for choosing the flat branch; either choice is
-- semantically identical.
-- ------------------------------------------------------------------
local function ctail_depth(form, env)
  if not is_cons(form) then return 0 end
  local h = form[1]
  if not (is_symbol(h) and not env[h.name]) then return 0 end
  local op = h.name
  if op == "if" then
    local th = car(cdr(cdr(form)))
    local rest = cdr(cdr(cdr(form)))
    local el = is_cons(rest) and car(rest) or nil
    local dt = ctail_depth(th, env)
    local de = el and ctail_depth(el, env) or 0
    if de <= dt then
      return math.max(dt, 1 + de)   -- else nested, then flat
    end
    return math.max(de, 1 + dt)     -- then nested, else flat
  elseif op == "and" or op == "or" then
    local b = cdr(cdr(form))
    return is_cons(b) and ctail_depth(car(b), env) or 0
  elseif op == "let" then
    local b = cdr(cdr(cdr(form)))
    return is_cons(b) and ctail_depth(car(b), env) or 0
  elseif op == "do" then
    local forms = to_array(cdr(form))
    if #forms == 0 then return 0 end
    return ctail_depth(forms[#forms], env)
  elseif op == "cond" then
    local m = 0
    local cur = cdr(form)
    while is_cons(cur) do
      local d = ctail_depth(car(cdr(cur[1])), env)
      if d > m then m = d end
      cur = cur[2]
    end
    return 1 + m
  elseif op == "type" then
    return ctail_depth(car(cdr(form)), env)
  end
  return 0
end

-- ------------------------------------------------------------------
-- Strict tests: the test of an if or cond clause and both operands of and/or
-- must be booleans. (if 1 a b) used to take the then branch with no error, since
-- Lua treats any value but nil and false as true. A form that can only give a
-- boolean goes unchecked; anything else is compiled as (shen.bc FORM), which is
-- BC(FORM), an ordinary call that raises on anything else.
-- ------------------------------------------------------------------
local function bc(form, env)
  if gives_boolean(form, env) then return form end
  return R.cons(R.intern("shen.bc"), R.cons(form, NIL))
end
-- The last operand of and/or is in tail position, and a tail call stays one:
-- (and (p X) (next Xs)) must not grow the stack, whichever function it calls. So
-- in a defun's tail the check goes to the leaves of its control forms, and a call
-- is left unchecked. Its value is this function's result, which whoever tests it
-- checks; only a caller that uses the result without testing it can see a
-- non-boolean. The same goes for a lambda or freeze body with no enclosing defun. In a
-- top-level form or a control form in value position nothing is a tail call, so a call
-- there is checked as well.
local NOT_A_TAIL_CALL = {}
for _, n in ipairs({
  "trap-error", "lambda", "freeze", "+", "-", "*", "/", "cons", "hd", "tl", "@p",
  "@v", "@s", "cn", "str", "pos", "tlstr", "intern", "absvector", "<-address",
  "address->", "n->string", "string->n", "value", "set", "get-time",
}) do NOT_A_TAIL_CALL[n] = true end
local function leave_as_tail_call(h, env)
  if VALUE_BODY or not (DEFUN_NAME or IN_FN_BODY) then return false end
  return not (is_symbol(h) and not env[h.name] and NOT_A_TAIL_CALL[h.name])
end
local function bc_tail(form, env)
  if not is_cons(form) then return bc(form, env) end
  local h = car(form)
  if not is_symbol(h) or env[h.name] then
    if gives_boolean(form, env) or not leave_as_tail_call(h, env) then return bc(form, env) end
    return form
  end
  local op = h.name
  local function rebuild(items)
    local r = NIL
    for i = #items, 1, -1 do r = R.cons(items[i], r) end
    return r
  end
  if op == "if" then
    local a = to_array(form)
    if #a == 4 then return rebuild({ h, a[2], bc_tail(a[3], env), bc_tail(a[4], env) }) end
  elseif op == "cond" then
    local a = to_array(form)
    for i = 2, #a do
      local cl = to_array(a[i])
      a[i] = rebuild({ cl[1], bc_tail(cl[2], env) })
    end
    return rebuild(a)
  elseif op == "do" then
    local a = to_array(form)
    a[#a] = bc_tail(a[#a], env)
    return rebuild(a)
  elseif op == "let" then
    local a = to_array(form)
    if #a == 4 and is_symbol(a[2]) then
      local inner = {}
      for k, v in pairs(env) do inner[k] = v end
      inner[a[2].name] = a[2].name
      return rebuild({ h, a[2], a[3], bc_tail(a[4], inner) })
    end
  elseif op == "type" then
    local a = to_array(form)
    a[2] = bc_tail(a[2], env)
    return rebuild(a)
  end
  if gives_boolean(form, env) or not leave_as_tail_call(h, env) then return bc(form, env) end
  return form
end

-- ------------------------------------------------------------------
-- ctail : tail position (emits statements; control-flow returns)
-- ------------------------------------------------------------------
function ctail(form, env)
  if not is_cons(form) then
    return ret(type(form)=="number" and cnum(form) or catom(form, env))
  end
  local head = car(form)
  if is_symbol(head) and not env[head.name] then
    local op = head.name
    -- under count sinking (see sink_branch) a branch opens its own count
    local ctail = (CNT and CNT.sink) and sink_branch or ctail
    if op == "if" then
      local test = car(cdr(form))
      local th   = car(cdr(cdr(form)))
      local rest = cdr(cdr(cdr(form)))
      local el   = is_cons(rest) and car(rest) or nil -- may be missing
      -- FLAT emission: nest only the shallower branch inside the guard block
      -- and emit the deeper branch as a plain statement sequence AFTER it.
      -- Every ctail-compiled branch ends in a control transfer (return / goto
      -- tco), so control reaches the flat branch exactly when the nested one
      -- was not taken -- semantics identical to the old fully-nested
      -- `if ... then ... else ... end`, but a then-spine of N pattern tests
      -- now costs O(1) nesting instead of N (LuaJIT parser rejects ~200).
      local pre, testc = cstmt_expr(bc(test, env), env)
      local dt = ctail_depth(th, env)
      local de = el and ctail_depth(el, env) or 0
      if de <= dt then
        -- nest else, flatten then (guard inverted; `not` exactly flips Lua
        -- truthiness, which is what the old `if (test)` dispatched on)
        local saved_cc = CCACHE
        CCACHE = child_cache()
        local els = el and ctail(el, env) or ret("false")
        CCACHE = saved_cc
        return pre .. "if not (" .. testc .. ") then " .. els .. " end "
               .. with_facts(test, env, ctail, th, env)
      else
        -- nest then, flatten else
        local saved_cc = CCACHE
        CCACHE = child_cache()
        local ths = with_facts(test, env, ctail, th, env)
        CCACHE = saved_cc
        return pre .. "if (" .. testc .. ") then " .. ths .. " end "
               .. ctail(el, env)
      end
    elseif op == "cond" then
      -- (cond (test res) ... )
      local clauses = to_array(cdr(form))
      local parts = {}
      for i=1,#clauses do
        local cl = clauses[i]
        local test = car(cl)
        local res  = car(cdr(cl))
        -- each result sits inside its own then-block: block-scope its chain cache
        local saved_cc = CCACHE
        CCACHE = child_cache()
        local resc = with_facts(test, env, ctail, res, env)
        CCACHE = saved_cc
        if i == 1 then
          parts[#parts+1] = "if (" .. cexpr(bc(test, env), env) .. ") then " .. resc
        else
          parts[#parts+1] = " elseif (" .. cexpr(bc(test, env), env) .. ") then " .. resc
        end
      end
      parts[#parts+1] = " else return ERR(\"cond failure\") end"
      return table.concat(parts)
    elseif op == "let" then
      local v   = car(cdr(form))
      local val = car(cdr(cdr(form)))
      local body= car(cdr(cdr(cdr(form))))
      local split = try_split_let(form, env)
      if split then return split end
      local lowered = try_lower_freeze_let(v, val, body, env)
      if lowered then return lowered end
      FNL.nloc = FNL.nloc + 1
      local ln = gen("v")
      local pre, valc = cstmt_expr(val, env)
      local e2 = extend(env, v.name, ln)
      local undo = push_value_facts(val, ln, env)
      local body_s = ctail(body, e2)
      undo()
      return pre .. "local " .. ln .. " = " .. valc .. "; " .. body_s
    elseif op == "do" then
      local forms = to_array(cdr(form))
      local s = {}
      for i=1,#forms-1 do
        local es = cexpr(forms[i], env)
        -- Turn intermediate do values into a statement with a block-scoped
        -- throwaway local. Valid Lua for any expression (var, call, etc.),
        -- and the local dies at `end`, so giant do-chains (42's
        -- stlib.initialise-*, shen.initialise-lambda-forms) still add no
        -- locals toward the 200-local limit. This used to be an IIFE,
        -- `(function() return E end)();`, which allocated a closure (FNEW)
        -- on every execution -- and FNEW is NYI in the LuaJIT trace
        -- compiler, so any loop running a `do` aborted its trace (#66).
        s[#s+1] = "do local _ = " .. es .. " end"
      end
      s[#s+1] = ctail(forms[#forms], env)
      return table.concat(s, " ")
    elseif op == "and" then
      -- FLAT emission (see the `if` case): the kernel's pattern-match guards
      -- are right-nested (and t1 (and t2 ...)) chains; nesting the second arg
      -- inside `then` cost one syntax level per test. The early-exit form is
      -- semantically identical and costs O(1) nesting per link.
      local a = car(cdr(form)); local b = car(cdr(cdr(form)))
      local pre, ac = cstmt_expr(bc(a, env), env)
      return pre .. "if not (" .. ac .. ") then " .. ret("false") .. " end "
             .. with_facts(a, env, ctail, bc_tail(b, env), env)
    elseif op == "or" then
      local a = car(cdr(form)); local b = car(cdr(cdr(form)))
      local pre, ac = cstmt_expr(bc(a, env), env)
      return pre .. "if (" .. ac .. ") then " .. ret("true") .. " end " .. ctail(bc_tail(b, env), env)
    elseif op == "trap-error" then
      local n0 = NTCOUNT
      local opt = try_trap_opt(form, env)
      if opt then return ret(opt, NTCOUNT ~= n0) end
      local expr = car(cdr(form))
      local handler = car(cdr(cdr(form)))
      -- (trap-error E H): if E raises a Shen exception, apply H to it.
      n0 = NTCOUNT
      local hc = cexpr(handler, env)
      local apply
      TCOUNT = TCOUNT + 1
      if NTCOUNT ~= n0 and CNT and CNT.ret then
        apply = "do local h = " .. hc .. "; " .. ret("APP(h, TOEXCN(res))") .. " end"
      else
        apply = ret("APP(" .. hc .. ", TOEXCN(res))")
      end
      return "local ok,res = pcall(function() return " .. cexpr(expr, env)
             .. " end); if ok then " .. ret("res") .. " else " .. apply .. " end"
    elseif op == "type" then
      return ctail(car(cdr(form)), env)
    elseif op == "lambda" or op == "freeze" then
      return ret(cexpr(form, env))
    else
      local ct = try_cont_thaw(form, env, true)
      if ct then return ct end
      local floated = try_let_float(form, env)
      if floated then return ctail(floated, env) end
      -- try_flatten_call_chain BEFORE try_self_tail: a >=16-deep last-arg
      -- chain must still flatten (parser nesting limit); it then keeps an
      -- ordinary tail call for the outer frame, which is always correct.
      -- EXCEPT for pure hd/tl accessor chains: flatten spends one Lua local
      -- per frame (a ~300-step pattern path would blow the 200-local limit),
      -- while the chain-CSE flush site below both budgets its locals (PT
      -- spill) and caches the steps for reuse by sibling branches.
      if not (chain_key(form, env)
              and C.ARITY["hd"] == 1 and C.ARITY["tl"] == 1) then
        local flat = try_flatten_call_chain(form, env)
        if flat then return flat end
      end
      -- Both the self-tail assignment's RHS list and an ordinary tail call's
      -- arguments evaluate left-to-right at this statement point, so give
      -- them a chain-hoist flush site too (deep accessor chains in recursive
      -- rule bodies would otherwise still nest past the parser limit).
      local saved_h = HOIST
      HOIST = { out = {}, pure = true }
      local selfjump = try_trmc_cons(form, env) or try_self_tail(form, env)
      if selfjump then
        local pre = table.concat(HOIST.out)
        HOIST = saved_h
        return pre .. selfjump
      end
      TAILPRE = nil
      local callc = ccall(form, env, true)
      local pre = table.concat(HOIST.out)
      HOIST = saved_h
      if TAILPRE then
        pre = pre .. "do " .. TAILPRE; TAILPRE = nil
        return pre .. ret(callc) .. " end"
      end
      return pre .. ret(callc)
    end
  else
    local floated = try_let_float(form, env)
    if floated then return ctail(floated, env) end
    local flat = try_flatten_call_chain(form, env)
    if flat then return flat end
    local saved_h = HOIST
    HOIST = { out = {}, pure = true }
    TAILPRE = nil
    local callc = ccall(form, env, true)
    local pre = table.concat(HOIST.out)
    HOIST = saved_h
    if TAILPRE then
      pre = pre .. "do " .. TAILPRE; TAILPRE = nil
      return pre .. ret(callc) .. " end"
    end
    return pre .. ret(callc)
  end
end

-- ------------------------------------------------------------------
-- top-level form compilation
-- ------------------------------------------------------------------
-- compile (defun NAME (PARAMS) BODY) -> Lua source registering into F-table.
local function SD_REF_SEEN(src) return src:find("SD[1]", 1, true) ~= nil end
C.SINK_COUNT = os.getenv("SHEN_SINK_COUNT") ~= "off"

-- Hot runtime helpers a defun's chunk binds as locals. A chunk global is a
-- hash lookup in ENV plus an identity guard on every use, in the interpreter
-- and on a trace alike; a never-reassigned local is an immutable upvalue,
-- which a trace folds to a constant. Only ENV entries fixed before any chunk
-- runs may be listed (not GET_OR, say, which install_native_stdlib sets later).
-- Only the names a body mentions are bound: each is an upvalue, and Lua allows
-- 60 per function (past that the width retry recompiles in wide mode).
local HOT_HELPERS = {
  "ADD", "SUB", "MUL", "DIV", "GT", "LT", "GE", "LE", "EQ", "HD", "TL",
  "APP1", "APP2", "APP3", "APP4", "APP", "MKFUN", "F", "NIL",
  "CUR2", "CUR3", "CUR4", "PRE2", "PRE3", "PRE4", "CUR2P", "CUR3P", "CUR4P",
  "TRMC_C", "TRMC_T", "CMT", "getmetatable", "setmetatable", "BC", "UPART",
}
local function helper_imports(a, b, c)
  -- wide mode budgets its upvalues without these
  if WIDE then return "" end
  local names = {}
  local find = string.find
  for i = 1, #HOT_HELPERS do
    local h = HOT_HELPERS[i]
    if find(a, h, 1, true) or find(b, h, 1, true) or (c and find(c, h, 1, true)) then
      names[#names + 1] = h
    end
  end
  -- Compose-facing Lua primitives are registered explicitly at runtime. A
  -- helper is imported only when the generated body mentions it, preserving
  -- the existing upvalue budget for ordinary kernel code.
  local direct_names = {}
  for _, d in pairs(C.DIRECT) do direct_names[#direct_names + 1] = d.env end
  table.sort(direct_names)
  for _, h in ipairs(direct_names) do
    if find(a, h, 1, true) or find(b, h, 1, true) or (c and find(c, h, 1, true)) then
      local seen = false
      for i = 1, #names do if names[i] == h then seen = true; break end end
      if not seen then names[#names + 1] = h end
    end
  end
  if #names == 0 then return "" end
  local l = table.concat(names, ", ")
  return "local " .. l .. " = " .. l .. "; "
end

local function cdefun(form)
  local name = car(cdr(form)).name
  local params = to_array(car(cdr(cdr(form))))
  local body = car(cdr(cdr(cdr(form))))
  local env = {}
  local lnames = {}
  for i=1,#params do
    local ln = gen("a")
    env[params[i].name] = ln
    lnames[i] = ln
  end
  C.ARITY[name] = #params
  local saved = CTX
  CTX = new_ctx()
  -- fresh chain-hoist state for the impl function (see CSE block above ccall)
  local saved_fnl, saved_cc = FNL, CCACHE
  FNL = new_fnl(true, #params)
  CCACHE = {}
  -- Self-tail-call -> loop lowering. Eligible unless:
  --   * the function is not PURELY tail-recursive -- some self-reference is a
  --     non-tail call, a partial application, or sits in a tail self-call's
  --     own arguments (see pure_tail_self: mixed lowering measurably regresses
  --     LuaJIT tracing, tak 2.1x), or
  --   * some lambda in the body closes over a param (its MKFUN upvalue would
  --     alias the mutating loop local; see lambda_captures_param), or
  --   * the name is an inlined 2-arg arithmetic prim (a self-call today
  --     compiles to the ADD/SUB/... numeric fast path, NOT a recursive call;
  --     lowering would change that pre-existing behavior).
  -- Semantics note: a lowered tail self-call no longer re-reads F[name] each
  -- iteration, so a mid-recursion redefinition of the function (or a track/
  -- step wrapper installed around F[name]) is not observed by an already-
  -- running loop. Non-tail self-calls and APP/partial calls are unaffected.
  local saved_self = SELF
  local trmc_st = { cons = false }
  if HAS_GOTO and not ARITH2[name] and pure_tail_self(body, name, #params, true)
     and not lambda_captures_param(body, env, {}) then
    SELF = { name = name, arity = #params, lnames = lnames, used = false }
  elseif C.TRMC and not ARITH2[name] and name ~= "cons"
     and pure_tail_self(body, name, #params, true, trmc_st) and trmc_st.cons then
    -- TRMC step body: its params never mutate (each TSTEP call is a fresh
    -- frame), so lambda_captures_param does not apply.
    SELF = { name = name, arity = #params, lnames = lnames, used = false,
             trmc = true, mode = gen("m") }
  else
    SELF = nil
  end
  local trmc = SELF ~= nil and SELF.trmc
  local saved_cont = CONT
  CONT = {}
  local saved_in, saved_dn = IN_IMPL, DEFUN_NAME
  local saved_fl, saved_fm = FREF_LIST, FREF_MAP
  IN_IMPL, DEFUN_NAME, FREF_LIST, FREF_MAP = true, name, {}, {}
  -- counted non-tail calls (see NT_SRC): impl counts itself, except a TRMC
  -- step function, whose calls go through the trampoline
  local saved_cnt = CNT
  local owner = nil
  if trmc then CNT = nil
  else
    owner = { used = false, tok = "\1" .. gen("k") .. "\1" }
    CNT = { owner = owner, ret = true }
  end
  local body_src
  if owner and SELF == nil and C.SINK_COUNT then
    CNT.params = #lnames > 0 and (", " .. table.concat(lnames, ", ")) or ""
    body_src = sink_branch(body, env)
    -- each branch that needs the count opens it; none is left for the top
    CTX.sd = CTX.sd or SD_REF_SEEN(body_src)
  else
    body_src = ctail(body, env)
  end
  CNT = saved_cnt
  local fref_decls = {}
  for i, r in ipairs(FREF_LIST) do
    fref_decls[i] = "local " .. r.ln .. " = F[" .. qstr(r.name) .. "];"
  end
  local lowered = SELF ~= nil and SELF.used and not trmc
  local trmc_used = trmc and SELF.used
  local trmc_mode = trmc and SELF.mode
  SELF = saved_self
  CONT = saved_cont
  IN_IMPL, DEFUN_NAME, FREF_LIST, FREF_MAP = saved_in, saved_dn, saved_fl, saved_fm
  if lowered then
    -- `while true` (not a bare backward goto) so LuaJIT emits a real LOOP
    -- bytecode -- the natural trace anchor. ::tco:: sits at the end of the
    -- block ("continue" idiom): every `goto tco` re-enters the loop with the
    -- params already reassigned; all other paths `return` out. let-locals are
    -- declared inside the block, so closures over them are closed at each
    -- iteration boundary (fresh per iteration).
    -- The extra inner `do ... end` is required by Lua's grammar: the flat
    -- statement sequences ctail now emits can legitimately end in a bare
    -- `return`, and `return` must be the LAST statement of its block -- the
    -- ::tco:: label may not follow it directly. Closing the inner block first
    -- keeps every return legal; `goto tco` still reaches the label (jumping
    -- to a label at the end of an enclosing block is the sanctioned
    -- "continue" idiom).
    body_src = "while true do do " .. body_src .. " end ::tco:: end"
  end
  if owner and owner.used then
    local dv = gen("d")
    body_src = (body_src:gsub(owner.tok, "SD[1] = " .. dv .. "; "))
    body_src = "local " .. dv .. " = SD[1]; if " .. dv .. " >= " .. SEG_FRAMES
      .. " then return SEG(impl" .. (#lnames > 0 and (", " .. table.concat(lnames, ", ")) or "")
      .. ") end; SD[1] = " .. dv .. " + 1; " .. body_src
  elseif owner then
    body_src = (body_src:gsub(owner.tok, ""))
  end
  -- chain-hoist spill table (only when the local budget was exceeded);
  -- declared outside the tco loop: every PT slot is written before it is read
  -- on every path of every iteration, so one table per call suffices.
  if FNL.pt then body_src = "local PT = {}; " .. body_src end
  if #fref_decls > 0 then body_src = table.concat(fref_decls, " ") .. " " .. body_src end
  FNL = saved_fnl
  CCACHE = saved_cc
  -- Hoisted (freeze ...) bodies AND value-position control-form bodies both go
  -- into a single chunk-scope KC table, built ONCE at load -- NOT inside impl.
  -- Each KC entry is a constant function abstracting its free vars as params
  -- (BIND snapshots a freeze's captures at the use site; a control form is just
  -- called). Because the table and its function literals are created once rather
  -- than on every impl call, the recursive typechecker no longer re-allocates a
  -- freeze-body table per inference. The BIND(KC[i],...) / KC[i](...) use sites
  -- stay flat, so deep CPS chains still compile under Lua's syntax-level limit.
  --
  -- We MUST forward-declare `local KC` and assign on a separate line so a KC
  -- body that references KC[j] (a nested hoist) captures KC as an upvalue.
  local kc_init = ""
  if #CTX.cbodies > 0 then
    local parts = { "local KC; KC = {" }
    for i, b in ipairs(CTX.cbodies) do
      parts[#parts+1] = "[" .. i .. "] = " .. b .. (i == #CTX.cbodies and "" or ",")
    end
    parts[#parts+1] = "};"
    kc_init = table.concat(parts, " ") .. " "
  end
  local nt_init = ""
  if CTX.nt or CTX.sd or (owner and owner.used) then
    nt_init = "local SD, SEG, SEGSELF = SD, SEG, SEGSELF; " .. (CTX.nt and NT_SRC or "")
  end
  -- (TLOOP below uses these whether or not the body names them)
  nt_init = helper_imports(kc_init, body_src, trmc_used and "setmetatable CMT NIL TRMC_C TRMC_T")
    .. nt_init
  CTX = saved
  local plist = table.concat(lnames, ", ")
  local src
  if trmc_used then
    local cm = #lnames > 0 and ", " or ""
    local tl = {}
    for i = 1, #lnames do tl[i] = "T" .. i end
    local tlist = table.concat(tl, ", ")
    src = "do " .. nt_init .. kc_init
      .. "local impl, TSTEP, TLOOP, TH" .. cm .. tlist .. "; "
      .. "TSTEP = function(" .. trmc_mode .. cm .. plist .. ") " .. body_src .. " end; "
      .. "TLOOP = function(h" .. cm .. plist .. ") "
      ..   "local head = setmetatable({h, NIL}, CMT); local last = head; "
      ..   "while true do "
      ..     "local k = TSTEP(true" .. cm .. plist .. "); "
      ..     "if k == TRMC_C then local c = setmetatable({TH, NIL}, CMT); last[2] = c; last = c; "
      ..     "elseif k ~= TRMC_T then last[2] = k; return head end "
      ..     (#lnames > 0 and (plist .. " = " .. tlist .. "; ") or "")
      ..     "TH" .. cm .. tlist .. " = nil; "
      ..   "end "
      .. "end; "
      .. "impl = function(" .. plist .. ") return TSTEP(false" .. cm .. plist .. ") end; "
      .. "F[" .. qstr(name) .. "] = impl; FA[impl] = " .. #params .. " end"
  else
    src = "do " .. nt_init .. kc_init
            .. "local function impl(" .. plist .. ") "
            .. body_src .. " end "
            .. "F[" .. qstr(name) .. "] = impl; FA[impl] = " .. #params .. " end"
  end
  return src
end
-- wide: compile in wide mode (see WIDE above)
local function cdefun_mode(form, wide)
  if not wide then return cdefun(form) end
  local saved = WIDE
  WIDE = true
  local ok, res = pcall(cdefun, form)
  WIDE = saved
  if not ok then error(res, 0) end
  return res
end
C.cdefun = cdefun_mode

-- Pre-scan a list of forms to register arities of all defuns (so mutual /
-- forward references compile as direct exact-arity calls).
function C.prescan(forms)
  for _,f in ipairs(forms) do
    if is_cons(f) and is_symbol(car(f)) and car(f).name == "defun" then
      local name = car(cdr(f)).name
      local params = car(cdr(cdr(f)))
      C.ARITY[name] = len(params)
    end
  end
end

-- expose expression compiler + a returning-chunk helper for eval
C.cexpr = cexpr
C.ctail = ctail
-- Run one whole compile. Its state lives in module locals that each compiler
-- function saves on entry and restores on the way out, which an error skips: a
-- malformed form left CTX set, and every later compile then emitted KC[i] or NT
-- references into a chunk that declares neither, so the session could no longer
-- evaluate anything. C.ARITY is restored too, so a defun that failed to compile
-- does not change how later calls to the old definition are compiled.
local function atomic_compile(arity_name, f, ...)
  local s_ctx, s_self, s_cont, s_ntcount, s_cnt, s_tcount, s_tailpre = CTX, SELF, CONT, NTCOUNT, CNT, TCOUNT, TAILPRE
  local s_in, s_dn, s_fl, s_fm, s_cc, s_hoist, s_fnl = IN_IMPL, DEFUN_NAME, FREF_LIST, FREF_MAP, CCACHE, HOIST, FNL
  local s_wide, s_tf = WIDE, TAIL_FORM
  local s_value, s_fn = VALUE_BODY, IN_FN_BODY
  local s_arity = arity_name and C.ARITY[arity_name]
  local ok, res = pcall(f, ...)
  if ok then return res end
  CTX, SELF, CONT, NTCOUNT, CNT, TCOUNT, TAILPRE = s_ctx, s_self, s_cont, s_ntcount, s_cnt, s_tcount, s_tailpre
  IN_IMPL, DEFUN_NAME, FREF_LIST, FREF_MAP, CCACHE, HOIST, FNL = s_in, s_dn, s_fl, s_fm, s_cc, s_hoist, s_fnl
  WIDE, TAIL_FORM = s_wide, s_tf
  VALUE_BODY, VALUE_NEXT = s_value, false
  IN_FN_BODY = s_fn
  for k in pairs(PROVEN) do PROVEN[k] = nil end
  for k in pairs(PROVEN_NUM) do PROVEN_NUM[k] = nil end
  if arity_name then C.ARITY[arity_name] = s_arity end
  error(res, 0)
end

function C.compile_expr_chunk(form)
  -- the chunk's one call is not counted (nt_call): a single frame
  return atomic_compile(nil, function()
    local expr = cexpr_tail(form, {})
    return helper_imports(expr, "") .. "return (" .. expr .. ")"
  end)
end

-- ------------------------------------------------------------------
-- Deeply nested applications. A long (+ a b c ...) macroexpands into one
-- right-nested call per argument, and Lua's parser limits how deep an
-- expression may go. C.split_deep names the inner calls with `let`, every
-- SPLIT_DEPTH levels, keeping left-to-right evaluation. prims.lua applies it
-- only to a form whose ordinary code failed to load.
-- ------------------------------------------------------------------
local SPLIT_DEPTH = 16
local split_wrap

-- form -> expression, its call depth; `binds` receives { name, value } pairs
-- that must be evaluated, in order, before the expression
local function split_expr(form, binds)
  if not is_cons(form) then return form, 0 end
  local head = car(form)
  local items = to_array(form)
  local op = is_symbol(head) and head.name
  local function rebuild()
    local acc = NIL
    for i = #items, 1, -1 do acc = cons(items[i], acc) end
    return acc
  end
  if op == "let" and #items == 4 then
    -- the value runs first, so its bindings may move out; the body's may not
    local d
    items[3], d = split_expr(items[3], binds)
    items[4] = split_wrap(items[4])
    return rebuild(), d + 1
  elseif op == "if" and #items == 4 then
    local d
    items[2], d = split_expr(items[2], binds)
    items[3], items[4] = split_wrap(items[3]), split_wrap(items[4])
    return rebuild(), d + 1
  elseif op == "cond" then
    for i = 2, #items do
      local clause = items[i]
      if is_cons(clause) and is_cons(cdr(clause)) then
        items[i] = cons(split_wrap(car(clause)),
                        cons(split_wrap(car(cdr(clause))), NIL))
      end
    end
    return rebuild(), 1
  elseif op == "lambda" and #items == 3 then
    items[3] = split_wrap(items[3])
    return rebuild(), 1
  elseif op == "and" or op == "or" or op == "do" or op == "freeze"
      or op == "trap-error" or op == "type" then
    -- some operands are conditional, delayed or guarded: nothing moves out
    local n = op == "type" and 2 or #items
    for i = 2, n do items[i] = split_wrap(items[i]) end
    return rebuild(), 1
  elseif op == "defun" then
    return form, 0
  end
  -- an application: operands run left to right (a symbol head names the
  -- function and is not an operand)
  local first = op and 2 or 1
  local own, depth, last = {}, 0, 0
  for i = first, #items do
    own[i] = {}
    local d
    items[i], d = split_expr(items[i], own[i])
    if d > depth then depth = d end
    if #own[i] > 0 then last = i end
  end
  for i = first, #items do
    for _, b in ipairs(own[i]) do binds[#binds + 1] = b end
    -- an operand left of one with bindings must be evaluated before them
    if i < last and is_cons(items[i]) then
      local v = R.intern(gen("shen-lua.split"))
      binds[#binds + 1] = { v, items[i] }
      items[i] = v
    end
  end
  depth = depth + 1
  local expr = rebuild()
  if depth >= SPLIT_DEPTH then
    local v = R.intern(gen("shen-lua.split"))
    binds[#binds + 1] = { v, expr }
    return v, 0
  end
  return expr, depth
end

function split_wrap(form)
  local binds = {}
  local expr = split_expr(form, binds)
  for i = #binds, 1, -1 do
    expr = cons(R.intern("let"), cons(binds[i][1], cons(binds[i][2], cons(expr, NIL))))
  end
  return expr
end

-- (defun F Params Body) or an expression, with deep call nests named by `let`
function C.split_deep(form)
  if is_cons(form) and is_symbol(car(form)) and car(form).name == "defun" then
    local a = to_array(form)
    return cons(a[1], cons(a[2], cons(a[3], cons(split_wrap(a[4]), NIL))))
  end
  return split_wrap(form)
end

-- compile any top-level form to a Lua statement string
function C.compile_top(form, wide)
  if is_cons(form) and is_symbol(car(form)) and car(form).name == "defun" then
    local nm = is_cons(cdr(form)) and car(cdr(form))
    return atomic_compile(is_symbol(nm) and nm.name or nil, cdefun_mode, form, wide)
  else
    -- a top-level expression: evaluate for side effects. Wrapped in do..end
    -- so a whole kernel file can be concatenated into ONE chunk (boot.lua's
    -- bytecode cache) without accumulating `local _` slots toward Lua's
    -- 200-locals-per-scope limit.
    return atomic_compile(nil, function()
      return "do local _ = " .. cexpr(form, {}) .. "; end"
    end)
  end
end

return C
