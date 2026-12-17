-- L1 compatibility contracts shared by the shen-jit library ports.
local J = require("shen_jit_numbers")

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

io.write(string.format("shen_jit L1: %d passed, %d failed\n", passed, failed))
os.exit(failed == 0 and 0 or 1)
