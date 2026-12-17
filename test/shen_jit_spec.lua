-- L1 compatibility contracts shared by the shen-jit library ports.
local J = require("shen_jit")

local passed, failed = 0, 0
local function check(ok, msg)
  if ok then passed = passed + 1 else failed = failed + 1; io.write("FAIL: ", msg, "\n") end
end
local function eq(got, want, msg) check(got == want, msg .. " (got " .. tostring(got) .. ")") end

eq(J.fixnum(9007199254740991), 9007199254740991, "largest exact fixnum")
check(pcall(J.fixnum, 9007199254740992) == false, "fixnum rejects imprecise integer")
eq(J.truncate(-3.75), -3, "truncate is toward zero")
eq(J.quotient(-7, 3), -2, "quotient is toward zero")
eq(J.remainder(-7, 3), -1, "remainder follows dividend sign")
check(pcall(J.quotient, 1, 0) == false, "quotient rejects zero divisor")

local b = J.bytes(12)
eq(J.bytes_length(b), 12, "byte length")
J.set_u8(b, 0, 0xff)
J.set_u8(b, 1, 0x01)
J.set_u8(b, 2, 0x02)
J.set_u8(b, 3, 0x80)
eq(J.u8(b, 0), 255, "u8")
eq(J.u16(b, 0), 511, "little-endian u16")
eq(J.u32(b, 0), 2147615231, "little-endian u32")
eq(J.s32(b, 0), -2147352065, "signed s32")
J.set_u32(b, 4, 0x78563412)
eq(J.u32(b, 4), 0x78563412, "u32 round-trip")
local w = J.s64(b, 4)
eq(w.lo, 0x78563412, "s64 low half")
eq(w.hi, 0, "s64 high half")
check(pcall(J.u8, b, 12) == false, "byte access checks end offset")
check(pcall(J.set_u8, b, 0, 256) == false, "u8 checks range")

io.write(string.format("shen_jit L1: %d passed, %d failed\n", passed, failed))
os.exit(failed == 0 and 0 or 1)
