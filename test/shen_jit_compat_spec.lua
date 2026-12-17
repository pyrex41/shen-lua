package.path = "./?.lua;" .. package.path
local C = require("port.shen_jit_compat")
local b = C.string_to_bytes("a\0\195\169")
assert(C.bytes_length(b) == 4)
assert(C.u8(b, 0) == 97 and C.u8(b, 1) == 0 and C.u8(b, 2) == 195)
assert(C.bytes_to_string(b, 2, 2) == "\195\169")
assert(C.bytes_length("abc") == 3 and C.u8("abc", 1) == 98)
assert(C.u8_set(b, 1, 255) == b and C.u8(b, 1) == 255)
assert(C.u16_set(b, 0, 0x1234) == b and C.u16(b, 0) == 0x1234)
assert(C.u32_set(b, 0, 0x12345678) == b and C.u32(b, 0) == 0x12345678)
assert(C.s32_set(b, 0, -1) == b and C.s32(b, 0) == -1)
assert(C.f64_set(C.bytes(8), 0, 1.25) and math.abs(C.f64(C.f64_set(C.bytes(8), 0, 1.25), 0) - 1.25) < 1e-12)
local cp = C.bytes(4); C.copy_bytes(cp, 0, "wxyz", 1, 3); assert(C.bytes_to_string(cp, 0, 3) == "xyz")
for text, hex in pairs({ [""] = "ef46db3751d8e999", ["a"] = "d24ec4f1a98c6e5b", ["abc"] = "44bc2cf5ad770999" }) do
  local out = C.bytes(8); C.xxh64(out, text, 0, #text, 1)
  local got = ""; for i = 7, 0, -1 do got = got .. string.format("%02x", C.u8(out, i)) end
  assert(got == hex, text .. " XXH64 mismatch: " .. got)
end
assert(C.same(b, b) and not C.same(b, C.bytes(4)))
local d = { ["x"] = { "x", 42 } }
assert(C.dict_find(d, "x")[2] == 42)
assert(C.pvar_offset({ offset = 7 }) == 7)
assert(C.primitives()["shen-jit.u8!"] == C.u8_set)
print("shen_jit_compat_spec: ok")
