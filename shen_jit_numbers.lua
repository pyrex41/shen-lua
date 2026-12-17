-- Numeric compatibility primitives for shen-jit library ports.
local M = {}
local function integer(x, name)
  if type(x) ~= "number" or x ~= math.floor(x) then error(name .. ": expected an integer", 2) end
  return x
end
function M.fixnum(x)
  x = integer(x, "fixnum")
  if x < -9007199254740991 or x > 9007199254740991 then error("fixnum: integer overflow", 2) end
  return x
end
function M.fixnum_q(x) return type(x) == "number" and x == math.floor(x) and x >= -9007199254740991 and x <= 9007199254740991 end
function M.float(x) if type(x) ~= "number" then error("float: expected a number", 2) end; return x + 0.0 end
function M.truncate(x)
  if type(x) ~= "number" or x ~= x or x == math.huge or x == -math.huge then error("truncate: non-finite number", 2) end
  return M.fixnum(x < 0 and math.ceil(x) or math.floor(x))
end
function M.quotient(a, b)
  a, b = integer(a, "quotient"), integer(b, "quotient")
  if b == 0 then error("quotient: division by zero", 2) end
  return M.fixnum((a < 0) ~= (b < 0) and math.ceil(a / b) or math.floor(a / b))
end
function M.remainder(a, b)
  a, b = integer(a, "remainder"), integer(b, "remainder")
  if b == 0 then error("remainder: division by zero", 2) end
  return M.fixnum(a - M.quotient(a, b) * b)
end
-- Register the names used by lib/numbers.shen. The optional arity table is
-- the same shape as prims.lua's FA table and lets compiler registration remain
-- explicit when a compose layer binds these as lua.* calls.
function M.register(F, FA)
  local entries = {
    ["shen-jit.fixnum?"] = { M.fixnum_q, 1 },
    ["shen-jit.float"] = { M.float, 1 },
    ["shen-jit.truncate"] = { M.truncate, 1 },
    ["shen-jit.quotient"] = { M.quotient, 2 },
    ["shen-jit.remainder"] = { M.remainder, 2 },
  }
  for name, e in pairs(entries) do F[name] = e[1]; if FA then FA[e[1]] = e[2] end end
  return entries
end
return M
