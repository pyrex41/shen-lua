package.path = "./?.lua;" .. package.path
local C = require("port.shen_jit_compat")
local b = C.string_to_bytes("a\0\195\169")
assert(C.bytes_length(b) == 4)
assert(C.u8(b, 0) == 97 and C.u8(b, 1) == 0 and C.u8(b, 2) == 195)
assert(C.bytes_to_string(b, 2, 2) == "\195\169")
assert(C.u8_set(b, 1, 255) == b and C.u8(b, 1) == 255)
assert(C.same(b, b) and not C.same(b, C.bytes(4)))
local d = { ["x"] = { "x", 42 } }
assert(C.dict_find(d, "x")[2] == 42)
assert(C.pvar_offset({ offset = 7 }) == 7)
assert(C.primitives()["shen-jit.u8!"] == C.u8_set)
print("shen_jit_compat_spec: ok")
