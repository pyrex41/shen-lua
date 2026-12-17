local shen = require("shen")
local reader = require("port.library_reader")
local E = require("port.exact_fixnum")
local ordinary = "(= 9007199254740992 9007199254740993)"
assert(shen.eval(ordinary) == true, "expected LuaJIT double semantics")
require("shen_jit_libraries")({"json"})
assert(shen.eval(ordinary) == true, "ordinary reader changed")
assert(shen.eval(reader.adapt(ordinary)) == false)
local literal = '"9007199254740993"'
assert(reader.adapt(literal) == literal)
for _, digits in ipairs({"9007199254740993","2305843009213693951","-2305843009213693952"}) do
  local value = shen.call("json.integer", shen.call("json.number", digits))
  assert(E.decimal(value) == digits)
  assert(not pcall(shen.call, "fx->number", value))
end
assert(not pcall(E.parse, "2305843009213693952"))
for _, token in ipairs({"2305843009213693952", "-2305843009213693952"}) do
  local expr = "(shen-jit.fixnum? "..token..")"
  assert(reader.eval(reader.adapt(expr)) == false)
end
print("LuaJIT library boundary passed")
