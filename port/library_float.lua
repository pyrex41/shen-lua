-- Preserve the kind of integral floats, including signed zero. Non-integral
-- floats already distinguish themselves from fixnums on both Lua hosts.
local E = require("port.exact_fixnum")
local values = setmetatable({}, {__mode="k"})
local mt = {__metatable="library float", __eq=function(a,b) return values[a] == values[b] end}
local function wrap(n)
  if n % 1 ~= 0 then return n end
  local x = setmetatable({},mt)
  values[x] = n
  return x
end
local function raw(x) return values[x] or x end
local function float(x) return values[x] or (type(x)=="number" and x%1 ~= 0) end
return function(P, bind)
  local F = P.F
  local convert, str, truncate = F["shen-jit.float"], F.str, F["shen-jit.truncate"]
  bind(P, "shen-jit.float", 1, function(x)
    if values[x] then return x end
    return wrap(convert(x))
  end)
  bind(P, "number?", 1, function(x) return type(x)=="number" or values[x]~=nil or E.is_box(x) end)
  bind(P, "str", 1, function(x)
    local n = values[x]
    if not n then return str(x) end
    if n == 0 then return 1/n < 0 and "-0.0" or "0.0" end
    if math.abs(n) >= 1e16 then
      for digits = 0,16 do
        local s = string.format("%."..digits.."e",n)
        if tonumber(s) == n then return (s:gsub("e%+", "e")) end
      end
    end
    return string.format("%.1f",n)
  end)
  bind(P, "shen-jit.truncate", 1, function(x) return truncate(raw(x)) end)
  bind(P, "sqrt", 1, function(x) return wrap(math.sqrt(raw(x))) end)
  for _, name in ipairs({"+","-","*","/","<",">","<=",">=","="}) do
    local old = F[name]
    bind(P,name,2,function(a,b)
      if not (float(a) or float(b)) then return old(a,b) end
      local x,y = raw(a),raw(b)
      if E.is_box(x) then x = convert(x) end
      if E.is_box(y) then y = convert(y) end
      local result = old(x,y)
      -- LuaJIT dual-number builds may fold an integral zero product to
      -- +0. Recover the IEEE sign from the two original operands.
      if result == 0 and (name == "*" or name == "/") then
        local function negative(v) return v < 0 or (v == 0 and 1/v < 0) end
        if negative(x) ~= negative(y) then result = -1/math.huge end
      end
      if type(result)=="number" then return wrap(result) end
      return result
    end)
  end
end
