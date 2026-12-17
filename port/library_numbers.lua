-- Compatibility values are confined to the explicitly loaded library ABI.
-- Never convert a rounded Lua integer back to a supposedly exact word.
local E = require("port.exact_fixnum")
local W = require("shen_jit_word")
local R = require("runtime")
local M = {}
local function bind(P, name, n, f)
  P.F[name], P.FA[f] = f, n
end
function M.module(P, name)
  local F = P.F
  if name == "numbers" then
    -- Use ordinary primitives for ordinary operands. Compiled arithmetic
    -- already dispatches to the F table when either operand is a box.
    local lt = E.lt
    local operations = {
      ["+"]=E.add, ["-"]=E.sub, ["*"]=E.mul, ["<"]=lt,
      [">"]=function(a,b) return lt(b,a) end,
      [">="]=function(a,b) return not lt(a,b) end,
      ["<="]=function(a,b) return not lt(b,a) end,
    }
    for key, op in pairs(operations) do
      local old = F[key]
      bind(P, key, 2, function(a,b)
        if E.is_box(a) or E.is_box(b) then return op(a,b) end
        return old(a,b)
      end)
    end
    local oldstr = F.str
    bind(P, "str", 1, function(x)
      if E.is_box(x) then return E.decimal(x) end
      return oldstr(x)
    end)
    for key, op in pairs({["fx+"]=E.add, ["fx-"]=E.sub, ["fx*"]=E.mul,
                         ["fx<"]=E.lt, fxquotient=E.quotient, fxremainder=E.remainder}) do
      bind(P, key, 2, op)
    end
    bind(P, "fx>", 2, function(a,b) return E.lt(b,a) end)
    bind(P, "fx>=", 2, function(a,b) return not E.lt(a,b) end)
    bind(P, "fx<=", 2, function(a,b) return not E.lt(b,a) end)
    bind(P, "fx->number", 1, function(x) return W.to_fixnum(E.to_word(x)) end)
    require("port.library_float")(P,bind)
  elseif name == "prop" then
    local max = E.parse("2305843009213693951")
    bind(P, "prop.rng-nat", 2, function(r, limit)
      if limit == 0 then return 0 end
      local w = F["word.shr"](F["prop.rng-next-word"](r), 3)
      local n = F["word.to-fixnum"](w)
      if limit == max then return n end
      return E.remainder(n, E.add(limit, 1))
    end)
  elseif name == "json" then
    -- Keep the upstream parser and token validator. Accumulate the original
    -- digits before ordinary Shen arithmetic can round the intermediate.
    local integer = assert(F["json.integer"])
    bind(P, "json.integer", 1, function(x)
      if R.is_cons(x) and x[1] == R.intern("number") and R.is_cons(x[2])
          and x[2][2] == R.NIL then
        local token = x[2][1]
        F["json.number"](token)
        local ok, value = pcall(E.parse, token)
        if not ok then return F["simple-error"]("json: number is not a decimal integer in the fixnum range") end
        return value
      end
      if E.is_box(x) then return x end
      return integer(x)
    end)
  elseif name == "codec" then
    -- Span analysis must reject an overflowing intermediate even when a
    -- later bit mask would make the final field size small.
    bind(P, "codec.scaled", 2, function(n, range)
      local a,b = E.mul(n, range[1]), E.mul(n, range[2][1])
      if E.lt(n,0) then a,b = b,a end
      return R.cons(a, R.cons(b, R.NIL))
    end)
  end
end
return M
