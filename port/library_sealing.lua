-- Shen/JIT v0.20, src/runtime/prims.c P_SEALEDP and P_SEALING,
-- src/runtime/loader.c. Enforce definitions at the live eval-kl boundary.
local R = require("runtime")
local states = setmetatable({}, {__mode="k"})
return function(P)
  if states[P] then return states[P] end
  local enabled, sealed = false, {}
  local function sealing(x)
    if R.is_symbol(x) then sealed[x.name] = nil
    elseif type(x) == "boolean" then enabled = x
    else return P.F["simple-error"]("sealing expects a symbol or boolean") end
    return x
  end
  local function seal(x)
    if x ~= R.intern("+") and x ~= R.intern("-") then
      return P.F["simple-error"]("shen-jit.seal: expected + or -")
    end
    sealing(x == R.intern("+"))
    return x
  end
  local function is_sealed(x)
    return R.is_symbol(x) and (sealed[x.name] == true or (enabled and not P.F[x.name]))
  end
  local eval = P.eval
  P.eval = function(form)
    if R.is_cons(form) and form[1] == R.intern("defun") and R.is_cons(form[2])
       and R.is_symbol(form[2][1]) then
      local name = form[2][1].name
      if sealed[name] then return P.F["simple-error"](name.." is sealed and cannot be redefined") end
      local result = eval(form)
      if enabled then sealed[name] = true end
      return result
    end
    return eval(form)
  end
  states[P] = {seal=seal, sealing=sealing, is_sealed=is_sealed}
  return states[P]
end
