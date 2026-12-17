-- Explicit diagnostic entry point. No hook is installed at ordinary boot.
local shen = require("shen")
local load_modules = require("shen_jit_libraries")
load_modules({"type-errors"})
local P, R = shen.prims, shen.runtime
local F, G = P.F, P.GLOBALS
local hook = "shen.*type-failure-hook*"
local source = "shen-jit.module.*checking-file*"
local failure = "shen-jit.module.*type-failure*"
local goals = "shen-jit.module.*failure-goals*"

local function checked_load(path)
  local original = F["shen.typecheck"]
  local old_tc, old_file, old_hook = G["shen.*tc*"], G[source], G[hook]
  local old_failure, old_goals = G[failure], G[goals]
  G[failure], G[goals] = R.NIL, R.NIL
  local function check(form, typ)
    if G[hook] ~= false then return original(form, typ) end
    G[source] = G["*checking-file*"] or path
    G[hook] = F["shen-jit.module.record-failure"]
    local ok, value = pcall(original, form, typ)
    G[hook], G[source] = old_hook, old_file
    if not ok then error(value, 0) end
    return value
  end
  P.FA[check] = 2
  F["shen.typecheck"] = check
  G["shen.*tc*"] = true
  local ok, value = pcall(shen.call, "load", path)
  F["shen.typecheck"] = original
  G["shen.*tc*"], G[source], G[hook] = old_tc, old_file, old_hook
  local location
  if not ok and R.is_cons(G[failure]) then
    local message = type(value) == "table" and value.msg or tostring(value)
    local classified, typed = pcall(F["shen-jit.module.type-failure?"], message)
    if classified and typed then
      local found, text = pcall(F["type-errors.where"], G[failure])
      if found and type(text) == "string" then location = text end
    end
  end
  G[failure], G[goals] = old_failure, old_goals
  if not ok then return nil, value, location end
  return value
end
return {load = checked_load}
