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
return M
